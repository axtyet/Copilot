package service_test

import (
	"context"
	"crypto/tls"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
)

// 宽松 TLS 客户端：同时信任多个本地测试证书（与 handler 市场图标测试同一取舍）。
func insecureIconClient() *http.Client {
	return &http.Client{Transport: &http.Transport{TLSClientConfig: &tls.Config{InsecureSkipVerify: true}}}
}

type remoteIconFetcher interface {
	FetchRemotePluginIcon(ctx context.Context, rawURL string) (service.IconAsset, error)
}

func newRemoteIconService(client *http.Client) remoteIconFetcher {
	opts := []service.PluginServiceOption{}
	if client != nil {
		opts = append(opts, service.WithPluginMarket("", client))
	}
	return service.NewPluginService(nil, nil, nil, opts...).(remoteIconFetcher)
}

// 合法 https 图片：返回字节与正确 Content-Type；第二次命中缓存，不再回源。
func TestFetchRemotePluginIcon_HappyAndCacheHit(t *testing.T) {
	hits := 0
	png := []byte("\x89PNG\r\n\x1a\n" + "fake-png-body")
	ts := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits++
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write(png)
	}))
	defer ts.Close()

	svc := newRemoteIconService(ts.Client())

	asset, err := svc.FetchRemotePluginIcon(context.Background(), ts.URL+"/icon.png")
	require.NoError(t, err)
	require.Equal(t, "image/png", asset.ContentType)
	require.Equal(t, png, asset.Data)

	asset, err = svc.FetchRemotePluginIcon(context.Background(), ts.URL+"/icon.png")
	require.NoError(t, err)
	require.Equal(t, png, asset.Data)
	require.Equal(t, 1, hits, "第二次应命中缓存，不再请求第三方")
}

// Content-Type 缺省 / octet-stream 时按内容嗅探 SVG。
func TestFetchRemotePluginIcon_SVGSniff(t *testing.T) {
	svg := []byte(`<svg xmlns="http://www.w3.org/2000/svg"><circle/></svg>`)
	ts := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/octet-stream")
		_, _ = w.Write(svg)
	}))
	defer ts.Close()

	svc := newRemoteIconService(ts.Client())
	asset, err := svc.FetchRemotePluginIcon(context.Background(), ts.URL+"/icon.bin")
	require.NoError(t, err)
	require.Equal(t, "image/svg+xml", asset.ContentType)
}

// 非图片类型拒绝。
func TestFetchRemotePluginIcon_RejectsNonImage(t *testing.T) {
	ts := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		_, _ = w.Write([]byte("not an image"))
	}))
	defer ts.Close()

	svc := newRemoteIconService(ts.Client())
	_, err := svc.FetchRemotePluginIcon(context.Background(), ts.URL+"/note.txt")
	require.Error(t, err)
}

// 超限拒绝（>2MB）。
func TestFetchRemotePluginIcon_RejectsOversized(t *testing.T) {
	big := make([]byte, 2<<20+1)
	ts := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write(big)
	}))
	defer ts.Close()

	svc := newRemoteIconService(ts.Client())
	_, err := svc.FetchRemotePluginIcon(context.Background(), ts.URL+"/big.png")
	require.Error(t, err)
}

// 非 https scheme 在入口就拒绝，不出网。
func TestFetchRemotePluginIcon_RejectsNonHTTPScheme(t *testing.T) {
	svc := newRemoteIconService(nil)
	for _, u := range []string{
		"http://example.com/icon.png",
		"data:image/png;base64,AAAA",
		"file:///etc/passwd",
		"https://user:pass@example.com/icon.png",
	} {
		_, err := svc.FetchRemotePluginIcon(context.Background(), u)
		require.Error(t, err, "url=%q", u)
	}
}

// 未注入测试客户端时走 SSRF 守卫：回环 / 私网地址拒绝（防 SSRF）。
func TestFetchRemotePluginIcon_RejectsLoopbackWithoutInjectedClient(t *testing.T) {
	ts := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write([]byte("x"))
	}))
	defer ts.Close()

	svc := newRemoteIconService(nil) // marketClient 未注入，走守卫 + 默认直连客户端
	_, err := svc.FetchRemotePluginIcon(context.Background(), ts.URL+"/icon.png")
	require.Error(t, err, "127.0.0.1 回环地址应被 SSRF 守卫拒绝")
}

// 重定向到非 https 地址逐跳拒绝；同协议 https 跳转允许跟随。
func TestFetchRemotePluginIcon_RedirectPolicy(t *testing.T) {
	png := []byte("\x89PNG\r\n\x1a\n" + "fake")
	target := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write(png)
	}))
	defer target.Close()

	// 跳到非 https：逐跳复核拦截。
	toHTTP := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Location", "http://127.0.0.1/icon.png")
		w.WriteHeader(http.StatusFound)
	}))
	defer toHTTP.Close()
	svc := newRemoteIconService(insecureIconClient())
	_, err := svc.FetchRemotePluginIcon(context.Background(), toHTTP.URL+"/go")
	require.Error(t, err, "重定向到 http 应被拒绝")

	// 跳到另一个 https 图标源：允许跟随。
	toHTTPS := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Location", target.URL+"/icon.png")
		w.WriteHeader(http.StatusFound)
	}))
	defer toHTTPS.Close()
	svc = newRemoteIconService(insecureIconClient())
	asset, err := svc.FetchRemotePluginIcon(context.Background(), toHTTPS.URL+"/go")
	require.NoError(t, err)
	require.Equal(t, png, asset.Data)
}
