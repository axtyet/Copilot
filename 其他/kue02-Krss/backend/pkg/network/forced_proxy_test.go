package network

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
)

// directRouteProvider 模拟「按域名规则全部直连」：强制代理客户端必须绕开它。
type directRouteProvider struct{}

func (directRouteProvider) ProxyURLForFeed(ctx context.Context, feedID int64) (string, bool) {
	return "", true
}

func (directRouteProvider) ProxyURLForHost(ctx context.Context, host string, feedID int64) (string, bool) {
	return "", true
}

func TestClientFactory_NewHTTPClientWithForcedProxy(t *testing.T) {
	var targetHits int32
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&targetHits, 1)
		_, _ = w.Write([]byte("direct"))
	}))
	defer target.Close()

	var proxyHits int32
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// 标准 HTTP 代理收到的是绝对 URL 请求；不是就说明客户端没走代理。
		if !r.URL.IsAbs() {
			http.Error(w, "not a proxy request", http.StatusBadRequest)
			return
		}
		atomic.AddInt32(&proxyHits, 1)
		_, _ = w.Write([]byte("via-proxy"))
	}))
	defer proxy.Close()

	// 全局代理为空（相当于未启用）且路由规则全部直连：强制代理仍必须直走 proxy。
	provider := &mockProvider{ipStack: "default"}
	factory := NewClientFactory(provider, provider).WithSourceProxy(directRouteProvider{})

	for _, rawProxy := range []string{proxy.URL, "smart:" + proxy.URL} {
		client, err := factory.NewHTTPClientWithForcedProxy(context.Background(), rawProxy, 5*time.Second)
		require.NoError(t, err)
		req, err := http.NewRequestWithContext(context.Background(), http.MethodGet, target.URL+"/asset", nil)
		require.NoError(t, err)
		resp, err := client.Do(req)
		require.NoError(t, err)
		body, readErr := io.ReadAll(resp.Body)
		_ = resp.Body.Close()
		require.NoError(t, readErr)
		require.Equal(t, "via-proxy", string(body))
	}

	require.Equal(t, int32(0), atomic.LoadInt32(&targetHits), "强制代理时不应直连目标")
	require.Equal(t, int32(2), atomic.LoadInt32(&proxyHits))
}

func TestClientFactory_NewHTTPClientWithForcedProxy_TestClient(t *testing.T) {
	expected := &http.Client{}
	factory := NewClientFactoryForTest(expected)
	got, err := factory.NewHTTPClientWithForcedProxy(context.Background(), "http://127.0.0.1:10808", 5*time.Second)
	require.NoError(t, err)
	require.Same(t, expected, got)
}

func TestClientFactory_NewHTTPClientWithForcedProxy_InvalidURL(t *testing.T) {
	factory := NewClientFactoryForTest(&http.Client{})
	for _, raw := range []string{
		"",
		"   ",
		"smart:",
		"not-a-url",
		"http://",
		"ftp://127.0.0.1:21",
		"://bad",
	} {
		client, err := factory.NewHTTPClientWithForcedProxy(context.Background(), raw, 5*time.Second)
		require.Error(t, err, "非法代理地址 %q 不能静默成立", raw)
		require.Nil(t, client)
	}
}
