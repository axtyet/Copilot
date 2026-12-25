package service_test

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/plugin"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"
)

// netPlugin 一个只为代抓测试存在的最小插件：只有 Meta 有意义，其余扩展点都返回空。
type netPlugin struct {
	meta plugin.Meta
}

func (p netPlugin) Meta() plugin.Meta                          { return p.meta }
func (p netPlugin) Actions() []plugin.Action                   { return nil }
func (p netPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p netPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p netPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

// newNetRegistry 造一个只注册了一个插件的注册表；enabled 控制启停。
func newNetRegistry(t *testing.T, id string, permissions []string, enabled bool) *plugin.Registry {
	t.Helper()
	r := plugin.NewRegistry()
	require.NoError(t, r.Register(netPlugin{meta: plugin.Meta{ID: id, Name: id, Permissions: permissions}}))
	if !enabled {
		require.True(t, r.SetEnabled(id, false))
	}
	return r
}

func TestPluginNet_Fetch_NoNetworkPermission(t *testing.T) {
	// 只声明 ui:custom、没有 network —— 必须 403。
	r := newNetRegistry(t, "comments", []string{plugin.PermissionUICustom}, true)
	svc := service.NewPluginNetService(r)
	_, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: "https://api.bilibili.com/x"})
	require.ErrorIs(t, err, service.ErrPluginNoNetworkPermission)
}

func TestPluginNet_Fetch_PluginNotFound(t *testing.T) {
	r := plugin.NewRegistry()
	svc := service.NewPluginNetService(r)
	_, err := svc.Fetch(context.Background(), "ghost", service.PluginNetRequest{URL: "https://api.bilibili.com/x"})
	require.ErrorIs(t, err, service.ErrPluginNotFound)
}

func TestPluginNet_Fetch_PluginDisabled(t *testing.T) {
	r := newNetRegistry(t, "comments", []string{plugin.PermissionNetwork}, false)
	svc := service.NewPluginNetService(r)
	_, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: "https://api.bilibili.com/x"})
	require.ErrorIs(t, err, service.ErrPluginDisabled)
}

func TestPluginNet_Fetch_HostNotAllowed(t *testing.T) {
	// 白名单外 host：在发请求前就被拒（allowPrivate=true 也一样，因为白名单是独立一层）。
	r := newNetRegistry(t, "comments", []string{plugin.PermissionNetwork}, true)
	svc := service.NewPluginNetService(r, service.WithPluginNetAllowPrivate(true))
	_, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: "https://example.org/x"})
	require.ErrorIs(t, err, service.ErrInvalid)
}

func TestPluginNet_Fetch_PrivateIPBlocked(t *testing.T) {
	// 即使 host 在白名单里，解析到 loopback 也必须被 SSRF 拦（默认开关 = 拒绝私网）。
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, "should not reach")
	}))
	defer srv.Close()

	r := newNetRegistry(t, "comments", []string{plugin.PermissionNetwork}, true)
	svc := service.NewPluginNetService(r, service.WithPluginNetHosts([]string{"127.0.0.1"}))
	_, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: srv.URL + "/x"})
	require.ErrorIs(t, err, service.ErrPluginNetBlocked)
}

func TestPluginNet_Fetch_GET_OK(t *testing.T) {
	var gotMethod string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotMethod = r.Method
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		_, _ = io.WriteString(w, `{"code":0,"data":"ok"}`)
	}))
	defer srv.Close()

	r := newNetRegistry(t, "comments", []string{plugin.PermissionNetwork}, true)
	svc := service.NewPluginNetService(r,
		service.WithPluginNetAllowPrivate(true), service.WithPluginNetHosts([]string{"127.0.0.1"}))
	resp, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: srv.URL + "/x"})
	require.NoError(t, err)
	require.Equal(t, http.MethodGet, gotMethod)
	require.Equal(t, http.StatusOK, resp.Status)
	require.Contains(t, resp.Headers["content-type"], "json")
	require.Equal(t, `{"code":0,"data":"ok"}`, resp.Body)
}

func TestPluginNet_Fetch_POST_Passthrough(t *testing.T) {
	var gotMethod, gotBody, gotReferer, gotSecret string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotMethod = r.Method
		b, _ := io.ReadAll(r.Body)
		gotBody = string(b)
		gotReferer = r.Header.Get("Referer")
		gotSecret = r.Header.Get("X-Secret") // 不在白名单，应被丢弃
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"ok":true}`)
	}))
	defer srv.Close()

	r := newNetRegistry(t, "comments", []string{plugin.PermissionNetwork}, true)
	svc := service.NewPluginNetService(r,
		service.WithPluginNetAllowPrivate(true), service.WithPluginNetHosts([]string{"127.0.0.1"}))
	resp, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{
		URL:    srv.URL + "/y",
		Method: "post", // 小写也要认
		Body:   `{"q":"hi"}`,
		Headers: map[string]string{
			"Referer":  "https://www.bilibili.com/",
			"X-Secret": "leak-me",
		},
	})
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, resp.Status)
	require.Equal(t, http.MethodPost, gotMethod)
	require.Equal(t, `{"q":"hi"}`, gotBody)
	require.Equal(t, "https://www.bilibili.com/", gotReferer, "白名单内的 referer 必须透传")
	require.Empty(t, gotSecret, "白名单外的请求头必须丢弃")
}

func TestPluginNet_Fetch_BodyTruncated(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		_, _ = io.WriteString(w, strings.Repeat("a", 100))
	}))
	defer srv.Close()

	r := newNetRegistry(t, "comments", []string{plugin.PermissionNetwork}, true)
	svc := service.NewPluginNetService(r,
		service.WithPluginNetAllowPrivate(true), service.WithPluginNetHosts([]string{"127.0.0.1"}),
		service.WithPluginNetMaxBytes(8))
	resp, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: srv.URL + "/x"})
	require.NoError(t, err)
	require.Len(t, resp.Body, 8, "响应体超过上限应被截断到上限")
}

func TestPluginNet_Fetch_Timeout(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		time.Sleep(300 * time.Millisecond)
		w.Header().Set("Content-Type", "text/plain")
		_, _ = io.WriteString(w, "late")
	}))
	defer srv.Close()

	r := newNetRegistry(t, "comments", []string{plugin.PermissionNetwork}, true)
	svc := service.NewPluginNetService(r,
		service.WithPluginNetAllowPrivate(true), service.WithPluginNetHosts([]string{"127.0.0.1"}),
		service.WithPluginNetTimeout(50*time.Millisecond))
	_, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: srv.URL + "/x"})
	require.ErrorIs(t, err, service.ErrPluginNetFetchFailed)
}

func TestPluginNet_Fetch_UnsupportedContentType(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write([]byte{0x89, 0x50, 0x4e, 0x47})
	}))
	defer srv.Close()

	r := newNetRegistry(t, "comments", []string{plugin.PermissionNetwork}, true)
	svc := service.NewPluginNetService(r,
		service.WithPluginNetAllowPrivate(true), service.WithPluginNetHosts([]string{"127.0.0.1"}))
	_, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: srv.URL + "/x"})
	require.ErrorIs(t, err, service.ErrPluginNetUnsupportedContentType)
}

func TestPluginNet_Fetch_RedirectTargetRevalidated(t *testing.T) {
	// 302 到白名单外的 host：重定向目标必须重新校验，拒绝。
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "http://not-allowed.example/evil", http.StatusFound)
	}))
	defer srv.Close()

	r := newNetRegistry(t, "comments", []string{plugin.PermissionNetwork}, true)
	svc := service.NewPluginNetService(r,
		service.WithPluginNetAllowPrivate(true), service.WithPluginNetHosts([]string{"127.0.0.1"}))
	_, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: srv.URL + "/x"})
	require.Error(t, err)
	require.ErrorIs(t, err, service.ErrInvalid)
}

func TestPluginNet_Fetch_InvalidScheme(t *testing.T) {
	r := newNetRegistry(t, "comments", []string{plugin.PermissionNetwork}, true)
	svc := service.NewPluginNetService(r)
	_, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: "ftp://api.bilibili.com/x"})
	require.ErrorIs(t, err, service.ErrInvalid)
}

func TestPluginNet_Fetch_InvalidMethod(t *testing.T) {
	r := newNetRegistry(t, "comments", []string{plugin.PermissionNetwork}, true)
	svc := service.NewPluginNetService(r)
	_, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: "https://api.bilibili.com/x", Method: "DELETE"})
	require.ErrorIs(t, err, service.ErrInvalid)
}

func TestPluginNet_Fetch_UsesProxyOnlyForConfiguredHosts(t *testing.T) {
	// 代理服务器：不管请求什么，都回 "via-proxy"，并记录被代理过。
	var proxied int
	proxySrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		proxied++
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		_, _ = w.Write([]byte("via-proxy"))
	}))
	defer proxySrv.Close()

	// 直连目标服务器：回 "direct"。
	var direct int
	targetSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		direct++
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		_, _ = w.Write([]byte("direct"))
	}))
	defer targetSrv.Close()

	t.Run("命中代理主机走代理", func(t *testing.T) {
		r := newNetRegistry(t, "comments", []string{plugin.PermissionNetwork}, true)
		svc := service.NewPluginNetService(r,
			service.WithPluginNetAllowPrivate(true),
			service.WithPluginNetHosts([]string{"127.0.0.1"}),
			service.WithPluginNetProxy(proxySrv.URL, []string{"127.0.0.1"}),
		)
		resp, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: "http://127.0.0.1:1/comment"})
		require.NoError(t, err)
		require.Equal(t, "via-proxy", resp.Body)
		require.Equal(t, 0, direct)
	})

	t.Run("不在代理名单的主机直连", func(t *testing.T) {
		before := proxied
		r := newNetRegistry(t, "comments", []string{plugin.PermissionNetwork}, true)
		svc := service.NewPluginNetService(r,
			service.WithPluginNetAllowPrivate(true),
			service.WithPluginNetHosts([]string{"127.0.0.1", "localhost"}),
			service.WithPluginNetProxy(proxySrv.URL, []string{"127.0.0.1"}),
		)
		// 目标用 localhost（不在代理名单），应直连。
		localURL := strings.Replace(targetSrv.URL, "127.0.0.1", "localhost", 1)
		resp, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: localURL + "/x"})
		require.NoError(t, err)
		require.Equal(t, "direct", resp.Body)
		require.Equal(t, before, proxied)
	})
}

// 装了统一出网客户端工厂时，代抓必须走工厂建出来的客户端（复用 Feed/全局代理与智能档）。
func TestPluginNet_Fetch_UsesClientFactory(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"via":"factory"}`)
	}))
	defer srv.Close()

	r := newNetRegistry(t, "comments", []string{plugin.PermissionNetwork}, true)
	factory := network.NewClientFactoryForTest(srv.Client())
	svc := service.NewPluginNetService(r,
		service.WithPluginNetAllowPrivate(true),
		service.WithPluginNetHosts([]string{"127.0.0.1"}),
		service.WithPluginNetClientFactory(factory),
	)
	resp, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: srv.URL, FeedID: 7})
	require.NoError(t, err)
	require.Equal(t, 200, resp.Status)
	require.Contains(t, resp.Body, "factory")
}

func TestPluginNet_Fetch_RiskControlDoesNotPauseRequests(t *testing.T) {
	var mu sync.Mutex
	calls := 0
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		mu.Lock()
		calls++
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		w.WriteHeader(http.StatusForbidden)
		_, _ = io.WriteString(w, `{"error":{"code":40352,"message":"系统监测到您的网络环境存在异常","need_login":false}}`)
	}))
	defer srv.Close()

	r := newNetRegistry(t, "comments", []string{plugin.PermissionNetwork}, true)
	svc := service.NewPluginNetService(r,
		service.WithPluginNetAllowPrivate(true), service.WithPluginNetHosts([]string{"127.0.0.1"}))
	req := service.PluginNetRequest{
		URL:     srv.URL + "/api/v4/comments",
		Headers: map[string]string{"Cookie": "z_c0=one"},
	}
	// 风控响应原样返回给插件判断，但不在宿主缓存/暂停请求：用户完成知乎安全验证后重试可立即生效。
	for i := 1; i <= 2; i++ {
		resp, err := svc.Fetch(context.Background(), "comments", req)
		require.NoError(t, err)
		require.Equal(t, http.StatusForbidden, resp.Status)
		require.Contains(t, resp.Body, "40352")
		mu.Lock()
		require.Equal(t, i, calls)
		mu.Unlock()
	}
}
