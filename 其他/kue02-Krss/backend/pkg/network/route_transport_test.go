package network

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
)

type fakeRouteProvider struct {
	routes map[string]string
}

func (p *fakeRouteProvider) ProxyURLForFeed(ctx context.Context, feedID int64) (string, bool) {
	return "", false
}

func (p *fakeRouteProvider) ProxyURLForHost(ctx context.Context, host string, feedID int64) (string, bool) {
	url, ok := p.routes[host]
	return url, ok
}

type fakeProxyProvider struct{ url string }

func (p *fakeProxyProvider) GetProxyURL(ctx context.Context) string { return p.url }

func TestRouteTransportResolveByHost(t *testing.T) {
	provider := &fakeRouteProvider{routes: map[string]string{
		"api.example.com": "",
		"cdn.example.com": "http://10.0.0.2:7890",
	}}
	factory := NewClientFactory(&fakeProxyProvider{url: "http://global:8080"}, &noopProvider{}).
		WithSourceProxy(provider)

	rt := factory.newRouteTransport(provider, 0, false, 0, "default")

	req := httptest.NewRequest(http.MethodGet, "http://api.example.com/x", nil)
	url, ok := rt.resolve(req)
	if !ok || url != "" {
		t.Fatalf("api.example.com want (\"\", true), got (%q, %v)", url, ok)
	}

	req = httptest.NewRequest(http.MethodGet, "http://cdn.example.com/x", nil)
	url, ok = rt.resolve(req)
	if !ok || url != "http://10.0.0.2:7890" {
		t.Fatalf("cdn.example.com want proxy url, got (%q, %v)", url, ok)
	}

	// 没配置规则的域：解析器返回 false，交给老的订阅/全局回落
	req = httptest.NewRequest(http.MethodGet, "http://other.example.com/x", nil)
	if _, ok := rt.resolve(req); ok {
		t.Fatal("other.example.com should fall back to legacy resolution")
	}
}

func TestRouteTransportCallerOverride(t *testing.T) {
	provider := &fakeRouteProvider{routes: map[string]string{"cdn.example.com": "http://10.0.0.2:7890"}}
	factory := NewClientFactory(&fakeProxyProvider{url: "http://global:8080"}, &noopProvider{}).
		WithSourceProxy(provider)
	rt := factory.newRouteTransport(provider, 0, false, 0, "default")

	// 调用方显式直连：压过域名规则
	req := httptest.NewRequest(http.MethodGet, "http://cdn.example.com/x", nil)
	req = req.WithContext(WithProxyOverride(req.Context(), ProxyOverrideDirect))
	if url, ok := rt.resolve(req); !ok || url != "" {
		t.Fatalf("override direct want \"\", got (%q, %v)", url, ok)
	}

	// 显式代理：用全局那套
	req = httptest.NewRequest(http.MethodGet, "http://cdn.example.com/x", nil)
	req = req.WithContext(WithProxyOverride(req.Context(), ProxyOverrideProxy))
	if url, _ := rt.resolve(req); url != "http://global:8080" {
		t.Fatalf("override proxy want global, got %q", url)
	}

	// 显式智能：smart: 前缀
	req = httptest.NewRequest(http.MethodGet, "http://cdn.example.com/x", nil)
	req = req.WithContext(WithProxyOverride(req.Context(), ProxyOverrideSmart))
	if url, _ := rt.resolve(req); url != "smart:http://global:8080" {
		t.Fatalf("override smart want smart:global, got %q", url)
	}
}

func TestClientFactoryUsesRouteTransportWhenProviderAvailable(t *testing.T) {
	provider := &fakeRouteProvider{routes: map[string]string{}}
	factory := NewClientFactory(&noopProvider{}, &noopProvider{}).WithSourceProxy(provider)

	client := factory.NewHTTPClientForFeed(context.Background(), 12, 0)
	if _, ok := client.Transport.(*RouteTransport); !ok {
		t.Fatalf("want *RouteTransport, got %T", client.Transport)
	}
	media := factory.NewMediaHTTPClient(context.Background(), 0)
	if _, ok := media.Transport.(*RouteTransport); !ok {
		t.Fatalf("want *RouteTransport for media, got %T", media.Transport)
	}
}

type recordingProvider struct {
	hosts []string
}

func (p *recordingProvider) ProxyURLForFeed(ctx context.Context, feedID int64) (string, bool) {
	return "", false
}

func (p *recordingProvider) ProxyURLForHost(ctx context.Context, host string, feedID int64) (string, bool) {
	p.hosts = append(p.hosts, host)
	return "", true
}

func TestRouteTransportFollowsRedirectWithPerHostLookup(t *testing.T) {
	var startHits, targetHits int
	mux := http.NewServeMux()
	mux.HandleFunc("/start", func(w http.ResponseWriter, r *http.Request) {
		startHits++
		http.Redirect(w, r, "/target", http.StatusFound)
	})
	mux.HandleFunc("/target", func(w http.ResponseWriter, r *http.Request) {
		targetHits++
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok"))
	})
	server := httptest.NewServer(mux)
	defer server.Close()

	provider := &recordingProvider{}
	factory := NewClientFactory(&noopProvider{}, &noopProvider{}).WithSourceProxy(provider)
	client := factory.NewHTTPClientForFeed(context.Background(), 0, 0)

	resp, err := client.Get(server.URL + "/start")
	if err != nil {
		t.Fatalf("get: %v", err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || startHits != 1 || targetHits != 1 {
		t.Fatalf("unexpected: status=%d start=%d target=%d", resp.StatusCode, startHits, targetHits)
	}
	if len(provider.hosts) != 2 {
		t.Fatalf("want 2 per-request host lookups (redirect re-resolved), got %v", provider.hosts)
	}
}

func TestMediaClientRouteTransportRange(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Range") != "bytes=0-3" {
			t.Errorf("range header lost: %q", r.Header.Get("Range"))
		}
		w.Header().Set("Content-Range", "bytes 0-3/10")
		w.WriteHeader(http.StatusPartialContent)
		_, _ = w.Write([]byte("abcd"))
	}))
	defer server.Close()

	provider := &fakeRouteProvider{routes: map[string]string{"127.0.0.1": ""}}
	factory := NewClientFactory(&noopProvider{}, &noopProvider{}).WithSourceProxy(provider)
	client := factory.NewMediaHTTPClient(context.Background(), 0)
	req, _ := http.NewRequest(http.MethodGet, server.URL, nil)
	req.Header.Set("Range", "bytes=0-3")
	resp, err := client.Do(req)
	if err != nil {
		t.Fatalf("media get: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusPartialContent {
		t.Fatalf("want 206, got %d", resp.StatusCode)
	}
}
