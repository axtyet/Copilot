package service_test

import (
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

// K0 · F2 通用出网（宿主代理）：二进制响应、逐域名授权门、限速与冷却、审计。

func newNetK0Service(t *testing.T, r *plugin.Registry, opts ...service.PluginNetOption) *service.PluginNetService {
	t.Helper()
	opts = append([]service.PluginNetOption{service.WithPluginNetAllowPrivate(true)}, opts...)
	return service.NewPluginNetService(r, opts...)
}

func TestPluginNet_BinaryResponseBase64(t *testing.T) {
	payload := []byte{0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0xff, 0x10}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write(payload)
	}))
	defer srv.Close()

	r := newNetRegistryWithHosts(t, "icon-fetcher", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	svc := newNetK0Service(t, r)
	resp, err := svc.Fetch(context.Background(), "icon-fetcher", service.PluginNetRequest{
		URL: srv.URL + "/a.png", ResponseEncoding: "base64",
	})
	require.NoError(t, err)
	require.Equal(t, "base64", resp.Encoding)
	require.Equal(t, base64.StdEncoding.EncodeToString(payload), resp.BodyBase64)
	require.Empty(t, resp.Body, "二进制走 base64 通道，文本字段是空的")
	require.Equal(t, "image/png", resp.ContentType)
	require.Equal(t, int64(len(payload)), resp.Size)
	require.False(t, resp.Truncated)
}

// 不声明 base64 就要二进制：文本通道照旧拒（既有语义不变）。
func TestPluginNet_BinaryWithoutEncodingStillRejected(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write([]byte{0x89, 0x50})
	}))
	defer srv.Close()

	r := newNetRegistryWithHosts(t, "icon-fetcher", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	svc := newNetK0Service(t, r)
	_, err := svc.Fetch(context.Background(), "icon-fetcher", service.PluginNetRequest{URL: srv.URL + "/a.png"})
	require.ErrorIs(t, err, service.ErrPluginNetUnsupportedContentType)
}

// 204 No Content（Miniflux 回写常见）不带 Content-Type：按无 body 响应放行，不判成不支持的类型。
func TestPluginNet_EmptyContentTypeNoBodyAllowed(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer srv.Close()

	r := newNetRegistryWithHosts(t, "icon-fetcher", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	svc := newNetK0Service(t, r)
	resp, err := svc.Fetch(context.Background(), "icon-fetcher", service.PluginNetRequest{URL: srv.URL + "/a"})
	require.NoError(t, err)
	require.Equal(t, http.StatusNoContent, resp.Status)
	require.Empty(t, resp.ContentType)
	require.Empty(t, resp.Body)
}

// 空 Content-Type 带小文本 body：同样放行文本读取。
func TestPluginNet_EmptyContentTypeTextBodyAllowed(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, "ok")
	}))
	defer srv.Close()

	r := newNetRegistryWithHosts(t, "icon-fetcher", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	svc := newNetK0Service(t, r)
	resp, err := svc.Fetch(context.Background(), "icon-fetcher", service.PluginNetRequest{URL: srv.URL + "/a"})
	require.NoError(t, err)
	require.Equal(t, "ok", resp.Body)
}

// application/octet-stream 仍是二进制：文本通道照旧拒。
func TestPluginNet_OctetStreamWithoutEncodingStillRejected(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/octet-stream")
		_, _ = w.Write([]byte{0x00, 0x01})
	}))
	defer srv.Close()

	r := newNetRegistryWithHosts(t, "icon-fetcher", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	svc := newNetK0Service(t, r)
	_, err := svc.Fetch(context.Background(), "icon-fetcher", service.PluginNetRequest{URL: srv.URL + "/a.bin"})
	require.ErrorIs(t, err, service.ErrPluginNetUnsupportedContentType)
}

// 二进制超上限是硬错误（413），不截断 —— 半张图对插件没有意义。
func TestPluginNet_BinaryTooLarge(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write(make([]byte, 4096))
	}))
	defer srv.Close()

	r := newNetRegistryWithHosts(t, "icon-fetcher", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	svc := newNetK0Service(t, r, service.WithPluginNetMaxBytes(1024))
	_, err := svc.Fetch(context.Background(), "icon-fetcher", service.PluginNetRequest{
		URL: srv.URL + "/a.png", ResponseEncoding: "base64",
	})
	require.ErrorIs(t, err, service.ErrPluginNetTooLarge)
}

// 逐域名授权门：拒绝时目标站一次都不该被打。
func TestPluginNet_AuthorizerDeniesBeforeRequest(t *testing.T) {
	var hits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		atomic.AddInt32(&hits, 1)
		_, _ = io.WriteString(w, "ok")
	}))
	defer srv.Close()

	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	var seenHost string
	svc := newNetK0Service(t, r, service.WithPluginNetAuthorizer(func(_ context.Context, _ string, host, _ string) error {
		seenHost = host
		return service.ErrPluginHostNotGranted
	}))
	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: srv.URL + "/x"})
	require.ErrorIs(t, err, service.ErrPluginHostNotGranted)
	require.Equal(t, "127.0.0.1", seenHost, "授权门拿到的是目标域名（不含端口）")
	require.Zero(t, atomic.LoadInt32(&hits), "被门挡住就不该发请求")

	entries := svc.Audit("probe", 10)
	require.Len(t, entries, 1)
	require.Equal(t, "denied", entries[0].Outcome)
	require.Equal(t, "127.0.0.1", entries[0].Host)
}

// 授权门排在 SSRF 检查之前：门过了才轮到「私网地址被拒」。
func TestPluginNet_AuthorizerRunsBeforeSSRFCheck(t *testing.T) {
	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	called := false
	svc := service.NewPluginNetService(r, service.WithPluginNetAuthorizer(func(context.Context, string, string, string) error {
		called = true
		return nil
	}))
	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: "http://127.0.0.1/x"})
	require.ErrorIs(t, err, service.ErrPluginNetBlocked)
	require.True(t, called)
}

func TestPluginNet_RateLimitAndCooldown(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		_, _ = io.WriteString(w, "ok")
	}))
	defer srv.Close()

	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	svc := newNetK0Service(t, r,
		service.WithPluginNetRateLimit(60, 2),
		service.WithPluginNetCooldown(2*time.Second))
	req := service.PluginNetRequest{URL: srv.URL + "/x"}
	ctx := context.Background()

	_, err := svc.Fetch(ctx, "probe", req)
	require.NoError(t, err)
	_, err = svc.Fetch(ctx, "probe", req)
	require.NoError(t, err)

	// 突发额度用完：第三、第四次都撞限速。
	_, err = svc.Fetch(ctx, "probe", req)
	require.ErrorIs(t, err, service.ErrPluginNetRateLimited)
	var limited service.PluginNetRateLimitError
	require.True(t, errors.As(err, &limited))
	require.Positive(t, limited.RetryAfter)
	require.LessOrEqual(t, limited.RetryAfter, 2*time.Second)

	_, err = svc.Fetch(ctx, "probe", req)
	require.ErrorIs(t, err, service.ErrPluginNetRateLimited)

	entries := svc.Audit("probe", 10)
	require.Len(t, entries, 4)
	require.Equal(t, "rate_limited", entries[0].Outcome, "新的在前")
	require.Equal(t, "ok", entries[3].Outcome)

	// 冷却窗口过去后恢复。
	time.Sleep(2100 * time.Millisecond)
	_, err = svc.Fetch(ctx, "probe", req)
	require.NoError(t, err)
}

// 上游 429：该插件进入冷却（按 Retry-After），窗口内不再打上游。
func TestPluginNet_Upstream429CoolsDown(t *testing.T) {
	var hits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		atomic.AddInt32(&hits, 1)
		w.Header().Set("Content-Type", "text/plain")
		w.Header().Set("Retry-After", "5")
		w.WriteHeader(http.StatusTooManyRequests)
	}))
	defer srv.Close()

	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	svc := newNetK0Service(t, r)
	req := service.PluginNetRequest{URL: srv.URL + "/x"}
	ctx := context.Background()

	resp, err := svc.Fetch(ctx, "probe", req)
	require.NoError(t, err)
	require.Equal(t, http.StatusTooManyRequests, resp.Status, "上游 429 本身照实回给插件")

	_, err = svc.Fetch(ctx, "probe", req)
	require.ErrorIs(t, err, service.ErrPluginNetRateLimited)
	require.EqualValues(t, 1, atomic.LoadInt32(&hits), "冷却窗口内不该再打上游")
}

func TestPluginNet_AuditKeepsOutcomes(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		if r.URL.Path == "/big" {
			_, _ = io.WriteString(w, fmt.Sprintf("%01024d", 1))
			return
		}
		_, _ = io.WriteString(w, "ok")
	}))
	defer srv.Close()

	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	svc := newNetK0Service(t, r, service.WithPluginNetMaxBytes(512))
	ctx := context.Background()

	_, err := svc.Fetch(ctx, "probe", service.PluginNetRequest{URL: srv.URL + "/ok", Method: http.MethodPost, Body: "x=1"})
	require.NoError(t, err)
	// 文本超上限是截断；声明 base64 的超上限才是硬错误 —— 这条走后者。
	_, err = svc.Fetch(ctx, "probe", service.PluginNetRequest{URL: srv.URL + "/big", ResponseEncoding: "base64"})
	require.ErrorIs(t, err, service.ErrPluginNetTooLarge)
	_, err = svc.Fetch(ctx, "probe", service.PluginNetRequest{URL: "http://127.0.0.1:1/nope"})
	require.Error(t, err)

	entries := svc.Audit("probe", 0)
	require.Len(t, entries, 3)
	require.Equal(t, "error", entries[0].Outcome)
	require.Equal(t, "error", entries[1].Outcome)
	require.Equal(t, "ok", entries[2].Outcome)
	require.Equal(t, http.MethodPost, entries[2].Method)
	require.Equal(t, int64(2), entries[2].Bytes)
	require.Equal(t, "probe", entries[2].Plugin)
	require.Empty(t, svc.Audit("another", 10), "审计按插件分")
}

// 别的插件的额度互不影响（限速是按插件算的）。
func TestPluginNet_RateLimitIsPerPlugin(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		_, _ = io.WriteString(w, "ok")
	}))
	defer srv.Close()

	r := plugin.NewRegistry()
	for _, id := range []string{"a", "b"} {
		require.NoError(t, r.Register(netPlugin{meta: plugin.Meta{
			ID: id, Name: id, Permissions: []string{plugin.PermissionNetwork},
			Network: &plugin.NetworkConfig{Hosts: []string{"127.0.0.1"}},
		}}))
	}
	svc := newNetK0Service(t, r,
		service.WithPluginNetRateLimit(60, 1),
		service.WithPluginNetCooldown(5*time.Second))
	ctx := context.Background()

	_, err := svc.Fetch(ctx, "a", service.PluginNetRequest{URL: srv.URL + "/x"})
	require.NoError(t, err)
	_, err = svc.Fetch(ctx, "a", service.PluginNetRequest{URL: srv.URL + "/x"})
	require.ErrorIs(t, err, service.ErrPluginNetRateLimited)
	_, err = svc.Fetch(ctx, "b", service.PluginNetRequest{URL: srv.URL + "/x"})
	require.NoError(t, err, "a 被限速不该连累 b")
}
