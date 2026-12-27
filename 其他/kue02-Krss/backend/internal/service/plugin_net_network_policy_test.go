package service_test

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"
)

type fixedProxyProvider struct{ url string }

func (p *fixedProxyProvider) GetProxyURL(context.Context) string { return p.url }

type defaultIPStackProvider struct{}

func (defaultIPStackProvider) GetIPStack(context.Context) string { return "default" }

// passThroughRoute 模拟生产里的 ProxySourceService：它实现 RouteProvider，
// 没配规则时返回 false，让 RouteTransport 回落全局代理。
type passThroughRoute struct{}

func (passThroughRoute) ProxyURLForFeed(context.Context, int64) (string, bool) { return "", false }

func (passThroughRoute) ProxyURLForHost(context.Context, string, int64) (string, bool) {
	return "", false
}

func registryWithNetwork(t *testing.T, mode string) *plugin.Registry {
	t.Helper()
	r := plugin.NewRegistry()
	require.NoError(t, r.Register(netPlugin{meta: plugin.Meta{
		ID:          "comments",
		Name:        "comments",
		Permissions: []string{plugin.PermissionNetwork},
		Network:     &plugin.NetworkConfig{Proxy: mode},
	}}))
	return r
}

// 插件 manifest 的 network.proxy 必须压过全局代理：direct 直连，inherit 跟全局。
func TestPluginNet_Fetch_ManifestNetworkPolicyOverridesGlobalProxy(t *testing.T) {
	var proxied int
	proxySrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		proxied++
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		_, _ = io.WriteString(w, "via-proxy")
	}))
	defer proxySrv.Close()

	targetSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		_, _ = io.WriteString(w, "direct")
	}))
	defer targetSrv.Close()

	factory := network.NewClientFactory(&fixedProxyProvider{url: proxySrv.URL}, defaultIPStackProvider{}).
		WithSourceProxy(passThroughRoute{})

	t.Run("direct 压过全局代理", func(t *testing.T) {
		before := proxied
		svc := service.NewPluginNetService(registryWithNetwork(t, plugin.NetworkProxyDirect),
			service.WithPluginNetAllowPrivate(true),
			service.WithPluginNetHosts([]string{"127.0.0.1"}),
			service.WithPluginNetClientFactory(factory),
		)
		resp, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: targetSrv.URL + "/x"})
		require.NoError(t, err)
		require.Equal(t, "direct", resp.Body)
		require.Equal(t, before, proxied)
	})

	t.Run("inherit 跟随全局代理", func(t *testing.T) {
		before := proxied
		svc := service.NewPluginNetService(registryWithNetwork(t, plugin.NetworkProxyInherit),
			service.WithPluginNetAllowPrivate(true),
			service.WithPluginNetHosts([]string{"127.0.0.1"}),
			service.WithPluginNetClientFactory(factory),
		)
		resp, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: targetSrv.URL + "/x"})
		require.NoError(t, err)
		require.Equal(t, "via-proxy", resp.Body)
		require.Equal(t, before+1, proxied)
	})

	t.Run("proxy 强制走全局节点", func(t *testing.T) {
		before := proxied
		svc := service.NewPluginNetService(registryWithNetwork(t, plugin.NetworkProxyProxy),
			service.WithPluginNetAllowPrivate(true),
			service.WithPluginNetHosts([]string{"127.0.0.1"}),
			service.WithPluginNetClientFactory(factory),
		)
		resp, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: targetSrv.URL + "/x"})
		require.NoError(t, err)
		require.Equal(t, "via-proxy", resp.Body)
		require.Equal(t, before+1, proxied)
	})

	t.Run("smart 无记忆且直连可达时直连", func(t *testing.T) {
		before := proxied
		svc := service.NewPluginNetService(registryWithNetwork(t, plugin.NetworkProxySmart),
			service.WithPluginNetAllowPrivate(true),
			service.WithPluginNetHosts([]string{"127.0.0.1"}),
			service.WithPluginNetClientFactory(factory),
		)
		resp, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: targetSrv.URL + "/x"})
		require.NoError(t, err)
		require.Equal(t, "direct", resp.Body)
		require.Equal(t, before, proxied)
	})

	t.Run("未知值按 inherit 处理", func(t *testing.T) {
		before := proxied
		svc := service.NewPluginNetService(registryWithNetwork(t, "bogus"),
			service.WithPluginNetAllowPrivate(true),
			service.WithPluginNetHosts([]string{"127.0.0.1"}),
			service.WithPluginNetClientFactory(factory),
		)
		resp, err := svc.Fetch(context.Background(), "comments", service.PluginNetRequest{URL: targetSrv.URL + "/x"})
		require.NoError(t, err)
		require.Equal(t, "via-proxy", resp.Body)
		require.Equal(t, before+1, proxied)
	})
}
