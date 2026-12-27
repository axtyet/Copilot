package service_test

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"
)

// K0 审查修复批 · P2-6（生产路径）：生产启动时 main.go 总会注入 WithPluginNetOutboundClient，
// 插件代抓走的是 network.ClientFactory 的 transport（直连 / HTTP 代理 / SOCKS / 智能档 / 域名路由），
// 简易客户端上那套拨号期复核够不着。这里走真实 Fetch 全链路，验证工厂路径的每条腿建连后都会复核
// 实际连上的远端 IP：checkTarget 看到公网记录、拨号时连上内网 ⇒ 拒绝，且一个字节都不发给上游。

type guardNetProvider struct {
	proxyURL string
	ipStack  string
}

func (p guardNetProvider) GetProxyURL(context.Context) string { return p.proxyURL }
func (p guardNetProvider) GetIPStack(context.Context) string  { return p.ipStack }

type guardRouteProvider struct{ routes map[string]string }

func (p guardRouteProvider) ProxyURLForHost(_ context.Context, host string, _ int64) (string, bool) {
	u, ok := p.routes[host]
	return u, ok
}

// ProxyURLForFeed 用不到（代抓没有订阅上下文，feedID=0），但 WithSourceProxy 要求实现。
func (p guardRouteProvider) ProxyURLForFeed(context.Context, int64) (string, bool) { return "", false }

type guardDomainMemory struct {
	mu    sync.Mutex
	store map[string]string
}

func (m *guardDomainMemory) MemoryModeFor(_ context.Context, host string) (string, bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	mode, ok := m.store[host]
	return mode, ok
}

func (m *guardDomainMemory) Remember(_ context.Context, host, mode string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.store[host] = mode
}

func (m *guardDomainMemory) snapshot() map[string]string {
	m.mu.Lock()
	defer m.mu.Unlock()
	return map[string]string(m.store)
}

func newGuardService(t *testing.T, hosts []string, factory *network.ClientFactory) *service.PluginNetService {
	t.Helper()
	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, hosts)
	return service.NewPluginNetService(r,
		service.WithPluginNetTimeout(5*time.Second),
		service.WithPluginNetResolver(publicIPResolver),
		service.WithPluginNetClientFactory(factory))
}

// ① 工厂路径下的 DNS rebinding：校验时解析到公网 IP（注入 resolver），拨号时实际连上 loopback ⇒ 拒绝。
func TestPluginNet_FactoryPath_RebindingBlocked(t *testing.T) {
	for _, tc := range []struct {
		name    string
		factory func(proxyURL string) *network.ClientFactory
	}{
		{
			name: "直连",
			factory: func(string) *network.ClientFactory {
				p := guardNetProvider{ipStack: "default"}
				return network.NewClientFactory(p, p)
			},
		},
		{
			name: "域名路由直连",
			factory: func(string) *network.ClientFactory {
				p := guardNetProvider{ipStack: "default"}
				return network.NewClientFactory(p, p).WithSourceProxy(guardRouteProvider{routes: map[string]string{"localhost": ""}})
			},
		},
		{
			name: "智能档",
			factory: func(proxyURL string) *network.ClientFactory {
				p := guardNetProvider{proxyURL: "smart:" + proxyURL, ipStack: "default"}
				return network.NewClientFactory(p, p)
			},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var hits, proxyHits atomic.Int64
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				hits.Add(1)
				w.Header().Set("Content-Type", "application/json")
				_, _ = w.Write([]byte(`{"ok":true}`))
			}))
			defer srv.Close()
			proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				proxyHits.Add(1)
				w.Header().Set("Content-Type", "application/json")
				_, _ = w.Write([]byte(`{"ok":true}`))
			}))
			defer proxy.Close()

			memory := &guardDomainMemory{store: map[string]string{}}
			svc := newGuardService(t, []string{"localhost"}, tc.factory(proxy.URL).WithDomainMemory(memory))

			_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{
				URL: strings.Replace(srv.URL, "127.0.0.1", "localhost", 1),
			})
			require.ErrorIs(t, err, service.ErrPluginNetBlocked)
			require.Zero(t, hits.Load(), "拨号期就该拦下，上游不该被打到")
			require.Zero(t, proxyHits.Load(), "守卫拒绝后不许换代理腿绕过")
			require.Empty(t, memory.snapshot(), "守卫拒绝不许写域记忆（会影响订阅抓取等非插件路径的路由）")
		})
	}
}

// ② 代理路径照旧可用：连上的是代理主机（多半是本机 127.0.0.1 的 Clash / Surge），按既有口径放行。
func TestPluginNet_FactoryPath_ProxyStillWorks(t *testing.T) {
	for _, tc := range []struct {
		name    string
		factory func(proxyURL string) *network.ClientFactory
	}{
		{
			name: "全局 HTTP 代理",
			factory: func(proxyURL string) *network.ClientFactory {
				p := guardNetProvider{proxyURL: proxyURL, ipStack: "default"}
				return network.NewClientFactory(p, p)
			},
		},
		{
			name: "域名路由代理",
			factory: func(proxyURL string) *network.ClientFactory {
				p := guardNetProvider{ipStack: "default"}
				return network.NewClientFactory(p, p).WithSourceProxy(guardRouteProvider{routes: map[string]string{"first.example": proxyURL}})
			},
		},
		{
			name: "智能档记住代理",
			factory: func(proxyURL string) *network.ClientFactory {
				p := guardNetProvider{proxyURL: "smart:" + proxyURL, ipStack: "default"}
				return network.NewClientFactory(p, p).
					WithDomainMemory(&guardDomainMemory{store: map[string]string{"first.example": "proxy"}})
			},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				require.Equal(t, "first.example", r.Host, "代理收到的应当是目标的绝对地址")
				w.Header().Set("Content-Type", "application/json")
				_, _ = w.Write([]byte(`{"ok":true}`))
			}))
			defer proxy.Close()

			svc := newGuardService(t, []string{"first.example"}, tc.factory(proxy.URL))
			resp, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: "http://first.example/x"})
			require.NoError(t, err)
			require.Equal(t, http.StatusOK, resp.Status)
			require.Equal(t, `{"ok":true}`, resp.Body)
		})
	}
}

// ③ 重定向每一跳都要复核：第一跳经代理（放行）302 到第二跳，第二跳直连到 loopback ⇒ 拒绝，上游一次都没被打到。
// 守卫挂在请求 context 上，http.Client 给每一跳的请求继承同一个 context，所以每一跳的连接都会被复核。
func TestPluginNet_FactoryPath_RedirectEachHopGuarded(t *testing.T) {
	t.Run("第二跳直连内网被拒", func(t *testing.T) {
		var hits, proxyHits atomic.Int64
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			hits.Add(1)
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"ok":true}`))
		}))
		defer srv.Close()
		proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			proxyHits.Add(1)
			require.Equal(t, "first.example", r.Host)
			http.Redirect(w, r, strings.Replace(srv.URL, "127.0.0.1", "localhost", 1)+"/b", http.StatusFound)
		}))
		defer proxy.Close()

		p := guardNetProvider{ipStack: "default"}
		factory := network.NewClientFactory(p, p).WithSourceProxy(guardRouteProvider{routes: map[string]string{
			"first.example": proxy.URL,
			"localhost":     "",
		}})
		svc := newGuardService(t, []string{"first.example", "localhost"}, factory)

		_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: "http://first.example/a"})
		require.ErrorIs(t, err, service.ErrPluginNetBlocked)
		require.Equal(t, int64(1), proxyHits.Load(), "第一跳经代理放行")
		require.Zero(t, hits.Load(), "第二跳拨号期就该拦下")
	})

	t.Run("两跳都在代理腿上照常成功", func(t *testing.T) {
		var proxyHits atomic.Int64
		proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			proxyHits.Add(1)
			require.Equal(t, "first.example", r.Host)
			if r.URL.Path == "/a" {
				http.Redirect(w, r, "http://first.example/b", http.StatusFound)
				return
			}
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"ok":true}`))
		}))
		defer proxy.Close()

		p := guardNetProvider{proxyURL: proxy.URL, ipStack: "default"}
		svc := newGuardService(t, []string{"first.example"}, network.NewClientFactory(p, p))
		resp, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: "http://first.example/a"})
		require.NoError(t, err)
		require.Equal(t, http.StatusOK, resp.Status)
		require.Equal(t, `{"ok":true}`, resp.Body)
		require.Equal(t, int64(2), proxyHits.Load())
	})
}
