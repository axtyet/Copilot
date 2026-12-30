package handler

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/labstack/echo/v4"
	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

func newBaseURLContext(target, host, forwardedProto string) echo.Context {
	req := httptest.NewRequest(http.MethodGet, target, nil)
	req.Host = host
	if forwardedProto != "" {
		req.Header.Set("X-Forwarded-Proto", forwardedProto)
	}
	e := echo.New()
	return e.NewContext(req, httptest.NewRecorder())
}

func runningRemoteItems(endpoints []plugin.RemoteAccessEndpoint) []service.RemoteAccessItem {
	return []service.RemoteAccessItem{{
		PluginID:  "demo-tunnel",
		State:     plugin.RemoteAccessStateRunning,
		Endpoints: endpoints,
	}}
}

func TestBaseURL_NonLoopbackKeepsOrigin(t *testing.T) {
	called := false
	h := NewPluginHandler(nil)
	h.remoteAccessLister = func(context.Context) (service.RemoteAccessListResult, error) {
		called = true
		return service.RemoteAccessListResult{}, nil
	}
	h.lanIPResolver = func() string {
		called = true
		return "192.168.1.20"
	}

	c := newBaseURLContext("/reader/entries", "krss.example", "https")
	require.Equal(t, "https://krss.example", h.baseURL(c))
	require.False(t, called, "非回环 origin 不应查询远程访问 / 局域网 IP")
}

func TestBaseURL_PrefersRemotePublicThenTailnet(t *testing.T) {
	t.Run("public 优先于 tailnet", func(t *testing.T) {
		snapshot := service.RemoteAccessListResult{Items: append(
			runningRemoteItems([]plugin.RemoteAccessEndpoint{
				{Label: "tailnet", URL: "http://tailnet.example:8080", Kind: plugin.RemoteAccessKindTailnet},
				{Label: "login", URL: "https://login.example/start", Kind: plugin.RemoteAccessKindLogin},
			}),
			runningRemoteItems([]plugin.RemoteAccessEndpoint{
				{Label: "public", URL: "https://pub.example", Kind: plugin.RemoteAccessKindPublic},
			})...,
		)}
		h := NewPluginHandler(nil)
		h.remoteAccessLister = func(context.Context) (service.RemoteAccessListResult, error) {
			return snapshot, nil
		}
		h.lanIPResolver = func() string { return "192.168.1.20" }

		c := newBaseURLContext("/reader/entries", "127.0.0.1:8090", "http")
		require.Equal(t, "https://pub.example", h.baseURL(c))
	})

	t.Run("只有 tailnet 时回落 tailnet", func(t *testing.T) {
		snapshot := service.RemoteAccessListResult{Items: runningRemoteItems([]plugin.RemoteAccessEndpoint{
			{Label: "login", URL: "https://login.example/start", Kind: plugin.RemoteAccessKindLogin},
			{Label: "tailnet", URL: "http://tailnet.example:8080", Kind: plugin.RemoteAccessKindTailnet},
		})}
		h := NewPluginHandler(nil)
		h.remoteAccessLister = func(context.Context) (service.RemoteAccessListResult, error) {
			return snapshot, nil
		}
		h.lanIPResolver = func() string { return "192.168.1.20" }

		c := newBaseURLContext("/reader/entries", "localhost:8090", "http")
		require.Equal(t, "http://tailnet.example:8080", h.baseURL(c))
	})
}

func TestBaseURL_RemoteUnavailableFallsBackLAN(t *testing.T) {
	h := NewPluginHandler(nil)
	h.remoteAccessLister = func(context.Context) (service.RemoteAccessListResult, error) {
		return service.RemoteAccessListResult{}, errors.New("授权仓储不可用")
	}
	h.lanIPResolver = func() string { return "192.168.1.20" }

	c := newBaseURLContext("/reader/entries", "127.0.0.1:8090", "http")
	require.Equal(t, "http://192.168.1.20:8090", h.baseURL(c))
}

func TestBaseURL_AllUnavailableFallsBackOrigin(t *testing.T) {
	h := NewPluginHandler(nil)
	h.remoteAccessLister = func(context.Context) (service.RemoteAccessListResult, error) {
		return service.RemoteAccessListResult{}, nil
	}
	h.lanIPResolver = func() string { return "" }

	c := newBaseURLContext("/reader/entries", "127.0.0.1:8090", "http")
	require.Equal(t, "http://127.0.0.1:8090", h.baseURL(c))
}

func TestBaseURL_LANPortOmittedWhenNoPortInHost(t *testing.T) {
	h := NewPluginHandler(nil)
	h.remoteAccessLister = func(context.Context) (service.RemoteAccessListResult, error) {
		return service.RemoteAccessListResult{}, nil
	}
	h.lanIPResolver = func() string { return "192.168.1.20" }

	c := newBaseURLContext("/reader/entries", "127.0.0.1", "http")
	require.Equal(t, "http://192.168.1.20", h.baseURL(c), "Host 无端口时不补 scheme 默认端口")
}

func TestBaseURL_InvalidRemoteURLsIgnored(t *testing.T) {
	snapshot := service.RemoteAccessListResult{Items: runningRemoteItems([]plugin.RemoteAccessEndpoint{
		{Label: "ftp", URL: "ftp://files.example", Kind: plugin.RemoteAccessKindPublic},
		{Label: "creds", URL: "https://user:pass@pub.example/path", Kind: plugin.RemoteAccessKindPublic},
		{Label: "query", URL: "https://pub.example/?x=1", Kind: plugin.RemoteAccessKindPublic},
		{Label: "garbage", URL: "not a url", Kind: plugin.RemoteAccessKindPublic},
		{Label: "tailnet", URL: "http://tailnet.example", Kind: plugin.RemoteAccessKindTailnet},
	})}
	h := NewPluginHandler(nil)
	h.remoteAccessLister = func(context.Context) (service.RemoteAccessListResult, error) {
		return snapshot, nil
	}
	h.lanIPResolver = func() string { return "192.168.1.20" }

	c := newBaseURLContext("/reader/entries", "127.0.0.1:8090", "http")
	require.Equal(t, "http://tailnet.example", h.baseURL(c))
}

func TestBaseURL_RemoteListCachedWithinTTL(t *testing.T) {
	calls := 0
	h := NewPluginHandler(nil)
	h.remoteAccessLister = func(context.Context) (service.RemoteAccessListResult, error) {
		calls++
		return service.RemoteAccessListResult{Items: runningRemoteItems([]plugin.RemoteAccessEndpoint{
			{Label: "public", URL: "https://pub.example", Kind: plugin.RemoteAccessKindPublic},
		})}, nil
	}
	h.lanIPResolver = func() string { return "192.168.1.20" }

	for i := 0; i < 3; i++ {
		c := newBaseURLContext("/reader/entries", "127.0.0.1:8090", "http")
		require.Equal(t, "https://pub.example", h.baseURL(c))
	}
	require.Equal(t, 1, calls, "远程访问清单在 TTL 内应只查询一次")
}

func TestBaseURL_LoopbackRemoteEndpointSkipped(t *testing.T) {
	snapshot := service.RemoteAccessListResult{Items: runningRemoteItems([]plugin.RemoteAccessEndpoint{
		{Label: "local", URL: "http://127.0.0.1:9090", Kind: plugin.RemoteAccessKindPublic},
		{Label: "local6", URL: "http://[::1]:9090", Kind: plugin.RemoteAccessKindTailnet},
	})}
	h := NewPluginHandler(nil)
	h.remoteAccessLister = func(context.Context) (service.RemoteAccessListResult, error) {
		return snapshot, nil
	}
	h.lanIPResolver = func() string { return "192.168.1.20" }

	c := newBaseURLContext("/reader/entries", "127.0.0.1:8090", "http")
	require.Equal(t, "http://192.168.1.20:8090", h.baseURL(c), "回环端点不能当作远程可达地址返回")
}

func TestBaseURL_IPv6LoopbackOriginAndLANBracket(t *testing.T) {
	h := NewPluginHandler(nil)
	h.remoteAccessLister = func(context.Context) (service.RemoteAccessListResult, error) {
		return service.RemoteAccessListResult{}, nil
	}
	h.lanIPResolver = func() string { return "2001:db8::1" }

	c := newBaseURLContext("/reader/entries", "[::1]:8090", "http")
	require.Equal(t, "http://[2001:db8::1]:8090", h.baseURL(c))

	c2 := newBaseURLContext("/reader/entries", "[::1]", "http")
	require.Equal(t, "http://[2001:db8::1]", h.baseURL(c2))
}

func TestBaseURL_RemoteFailureCachedWithinTTL(t *testing.T) {
	calls := 0
	h := NewPluginHandler(nil)
	h.remoteAccessLister = func(context.Context) (service.RemoteAccessListResult, error) {
		calls++
		return service.RemoteAccessListResult{}, errors.New("插件不可达")
	}
	h.lanIPResolver = func() string { return "192.168.1.20" }

	for i := 0; i < 3; i++ {
		c := newBaseURLContext("/reader/entries", "127.0.0.1:8090", "http")
		require.Equal(t, "http://192.168.1.20:8090", h.baseURL(c))
	}
	require.Equal(t, 1, calls, "失败结果同样在 TTL 内缓存，避免反复 RPC 插件")
}

func TestBaseURL_LANIPCachedWithinTTL(t *testing.T) {
	calls := 0
	h := NewPluginHandler(nil)
	h.remoteAccessLister = func(context.Context) (service.RemoteAccessListResult, error) {
		return service.RemoteAccessListResult{}, nil
	}
	h.lanIPResolver = func() string {
		calls++
		return "192.168.1.20"
	}

	for i := 0; i < 3; i++ {
		c := newBaseURLContext("/reader/entries", "127.0.0.1:8090", "http")
		require.Equal(t, "http://192.168.1.20:8090", h.baseURL(c))
	}
	require.Equal(t, 1, calls, "局域网 IP 探测结果在 TTL 内应复用")
}

func TestBaseURL_InvalidLANIPRejected(t *testing.T) {
	h := NewPluginHandler(nil)
	h.remoteAccessLister = func(context.Context) (service.RemoteAccessListResult, error) {
		return service.RemoteAccessListResult{}, nil
	}
	h.lanIPResolver = func() string { return "127.0.0.1" }

	c := newBaseURLContext("/reader/entries", "127.0.0.1:8090", "http")
	require.Equal(t, "http://127.0.0.1:8090", h.baseURL(c), "回环 IP 不能作为局域网地址，应回落原 origin")
}

func TestIsLoopbackHost(t *testing.T) {
	loopback := []string{
		"localhost", "LOCALHOST", "localhost.", "127.0.0.1", "127.1.2.3", "::1",
		"[::1]", "::1%lo0", "[::1%lo0]", "0.0.0.0", "::",
	}
	for _, host := range loopback {
		require.True(t, isLoopbackHost(host), host)
	}
	nonLoopback := []string{"192.168.1.1", "10.0.0.5", "pub.example", "tailnet.example", "172.16.0.1", "example.localhost.com"}
	for _, host := range nonLoopback {
		require.False(t, isLoopbackHost(host), host)
	}
}

func TestNormalizeOrigin(t *testing.T) {
	valid := map[string]string{
		"https://pub.example":          "https://pub.example",
		"http://tailnet.example:8080/": "http://tailnet.example:8080",
		" HTTPS://pub.example ":        "https://pub.example",
	}
	for in, want := range valid {
		require.Equal(t, want, normalizeOrigin(in), in)
	}
	invalid := []string{
		"", "ftp://files.example", "https://user:pass@pub.example", "not a url",
		"http://", "javascript:alert(1)", "https://pub.example/path",
		"https://pub.example/?a=1#frag",
	}
	for _, in := range invalid {
		require.Empty(t, normalizeOrigin(in), in)
	}
}

func TestIsVirtualNIC(t *testing.T) {
	for _, name := range []string{"veth123", "docker0", "bridge100", "utun3", "tailscale0", "vmenet0", "vme0", "pdvnet0", "vnic0", "zt0"} {
		require.True(t, isVirtualNIC(name), name)
	}
	for _, name := range []string{"en0", "en1", "eth0", "wlan0"} {
		require.False(t, isVirtualNIC(name), name)
	}
}
