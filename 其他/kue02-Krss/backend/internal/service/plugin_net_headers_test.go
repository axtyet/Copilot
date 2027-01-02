package service_test

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

// headerCaptureServer 把收到的请求头按 canonical 名记进 got，便于断言透传 / 丢弃。
func headerCaptureServer(got map[string]string) *httptest.Server {
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		for name := range r.Header {
			got[name] = r.Header.Get(name)
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"ok":true}`))
	}))
}

// TestPluginNet_DeclaredRequestHeaderPassed manifest 声明的附加头透传；未声明的同源签名头被丢弃。
func TestPluginNet_DeclaredRequestHeaderPassed(t *testing.T) {
	got := map[string]string{}
	srv := headerCaptureServer(got)
	defer srv.Close()

	r := newNetRegistryWithNetwork(t, "probe", []string{plugin.PermissionNetwork}, true, &plugin.NetworkConfig{
		Hosts:          []string{"127.0.0.1"},
		RequestHeaders: []string{"x-zse-96"},
	})
	svc := service.NewPluginNetService(r, service.WithPluginNetAllowPrivate(true))

	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{
		URL: srv.URL + "/x",
		Headers: map[string]string{
			"x-zse-96": "v2/abc",
			"x-zse-93": "101_3_3.0",
			"referer":  "https://example.com/",
		},
	})
	require.NoError(t, err)
	require.Equal(t, "v2/abc", got["X-Zse-96"])
	_, has93 := got["X-Zse-93"]
	require.False(t, has93, "未声明的 x-zse-93 不再隐式放行")
	require.Equal(t, "https://example.com/", got["Referer"])
}

// TestPluginNet_DeclaredAuthorizationPassed 显式声明的 Authorization 透传给第三方 API
// （插件自己的 PAT / Bearer 凭证）；代理认证等敏感头仍被剔除。
func TestPluginNet_DeclaredAuthorizationPassed(t *testing.T) {
	got := map[string]string{}
	srv := headerCaptureServer(got)
	defer srv.Close()

	r := newNetRegistryWithNetwork(t, "probe", []string{plugin.PermissionNetwork}, true, &plugin.NetworkConfig{
		Hosts:          []string{"127.0.0.1"},
		RequestHeaders: []string{"authorization", "x-custom-abc"},
	})
	svc := service.NewPluginNetService(r, service.WithPluginNetAllowPrivate(true))

	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{
		URL: srv.URL + "/x",
		Headers: map[string]string{
			"authorization":       "Bearer secret",
			"proxy-authorization": "Basic x",
			"x-custom-abc":        "ok",
		},
	})
	require.NoError(t, err)
	require.Equal(t, "Bearer secret", got["Authorization"])
	require.Equal(t, "ok", got["X-Custom-Abc"])
	_, hasProxy := got["Proxy-Authorization"]
	require.False(t, hasProxy)
}

// TestPluginNet_SensitiveAndInvalidDeclaredHeadersDropped 敏感 / 逐跳 / 非法 token 名即使声明也被剔除。
func TestPluginNet_SensitiveAndInvalidDeclaredHeadersDropped(t *testing.T) {
	got := map[string]string{}
	srv := headerCaptureServer(got)
	defer srv.Close()

	r := newNetRegistryWithNetwork(t, "probe", []string{plugin.PermissionNetwork}, true, &plugin.NetworkConfig{
		Hosts: []string{"127.0.0.1"},
		RequestHeaders: []string{
			"x-custom-abc", "proxy-authorization", "x bad!",
		},
	})
	svc := service.NewPluginNetService(r, service.WithPluginNetAllowPrivate(true))

	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{
		URL: srv.URL + "/x",
		Headers: map[string]string{
			"x-custom-abc":        "ok",
			"authorization":       "Bearer secret",
			"proxy-authorization": "Basic x",
			"x bad!":              "nope",
		},
	})
	require.NoError(t, err)
	require.Equal(t, "ok", got["X-Custom-Abc"])
	_, hasAuth := got["Authorization"]
	require.False(t, hasAuth, "未声明的 authorization 仍丢弃")
	_, hasProxy := got["Proxy-Authorization"]
	require.False(t, hasProxy)
	_, hasBad := got["X Bad!"]
	require.False(t, hasBad)
}

// TestPluginNet_UndeclaredZhihuHeadersNotWhitelisted 旧契约里隐式放行的知乎签名头，
// 未在 manifest 声明时一律不再透传。
func TestPluginNet_UndeclaredZhihuHeadersNotWhitelisted(t *testing.T) {
	got := map[string]string{}
	srv := headerCaptureServer(got)
	defer srv.Close()

	r := newNetRegistryWithNetwork(t, "probe", []string{plugin.PermissionNetwork}, true, &plugin.NetworkConfig{
		Hosts: []string{"127.0.0.1"},
	})
	svc := service.NewPluginNetService(r, service.WithPluginNetAllowPrivate(true))

	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{
		URL: srv.URL + "/x",
		Headers: map[string]string{
			"x-zse-93": "101_3_3.0",
			"x-zse-96": "v2/x",
		},
	})
	require.NoError(t, err)
	_, has93 := got["X-Zse-93"]
	_, has96 := got["X-Zse-96"]
	require.False(t, has93)
	require.False(t, has96)
}
