package service

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"

	"krss/backend/pkg/network"
)

// 外部图标拉取与缓存：manifest/registry 声明的 https 图标由宿主代理拉取，不 302 把用户 IP
// 暴露给第三方；按 URL 内存缓存，成功长缓存、失败短缓存，避免每次打开插件页都打第三方。

const (
	// pluginIconRemoteTimeout 单次外部图标拉取超时。
	pluginIconRemoteTimeout = 10 * time.Second
	// pluginIconCacheTTL 成功图标缓存时长。
	pluginIconCacheTTL = 10 * time.Minute
	// pluginIconFailCacheTTL 失败结果短缓存：拉取失败也缓存一会儿，避免刷新即回源打第三方。
	pluginIconFailCacheTTL = 30 * time.Second
)

var errPluginIconRemote = errors.New("plugin icon fetch failed")

type pluginIconRemoteEntry struct {
	data        []byte
	contentType string
	fetched     time.Time
	failed      bool
}

var pluginIconRemoteCache = struct {
	mu sync.Mutex
	m  map[string]pluginIconRemoteEntry
}{m: map[string]pluginIconRemoteEntry{}}

// FetchRemotePluginIcon 校验并拉取一个外部 https 图标，按 URL 内存缓存。
// 非法 scheme / host / 非图片类型 / 超限 / 私网地址 / 重定向到非 https 或私网一律拒绝，返回 errPluginIconNotFound。
func (s *pluginService) FetchRemotePluginIcon(ctx context.Context, rawURL string) (IconAsset, error) {
	u, ok := pluginIconExternalURL(rawURL)
	if !ok {
		return IconAsset{}, errPluginIconNotFound
	}

	pluginIconRemoteCache.mu.Lock()
	if e, ok := pluginIconRemoteCache.m[u]; ok {
		ttl := pluginIconCacheTTL
		if e.failed {
			ttl = pluginIconFailCacheTTL
		}
		if time.Since(e.fetched) < ttl {
			pluginIconRemoteCache.mu.Unlock()
			if e.failed {
				return IconAsset{}, errPluginIconNotFound
			}
			return IconAsset{Data: e.data, ContentType: e.contentType}, nil
		}
	}
	pluginIconRemoteCache.mu.Unlock()

	data, contentType, err := s.fetchRemotePluginIcon(ctx, u)

	pluginIconRemoteCache.mu.Lock()
	pluginIconRemoteCache.m[u] = pluginIconRemoteEntry{
		data:        data,
		contentType: contentType,
		fetched:     time.Now(),
		failed:      err != nil,
	}
	pluginIconRemoteCache.mu.Unlock()

	if err != nil {
		return IconAsset{}, errPluginIconNotFound
	}
	return IconAsset{Data: data, ContentType: contentType}, nil
}

// fetchRemotePluginIcon 实际出网拉取：SSRF 守卫 + 逐跳重定向复核 + 大小 / 类型限制。
func (s *pluginService) fetchRemotePluginIcon(ctx context.Context, rawURL string) ([]byte, string, error) {
	// 显式注入 marketClient 的测试 / 私有源场景跳过首轮 SSRF 主机守卫（与 InstallFromMarket 同一取舍）；
	// 逐跳重定向复核始终挂载：跳到非 https 一律拒绝，未注入时再对每一跳做私网 / 回环校验。
	injected := s.marketClient != nil
	if !injected {
		if guardErr := network.CheckURLHost(ctx, rawURL); guardErr != nil {
			return nil, "", fmt.Errorf("%w: %v", errPluginIconRemote, guardErr)
		}
	}
	client := s.marketHTTPClient(ctx, pluginIconRemoteTimeout)
	guarded := *client
	if !injected {
		// 拨号阶段也走 SSRF 守卫：固定用已校验的 IP 直连，堵住「预检查解析一次、真正拨号再解析一次」
		// 之间的 DNS rebinding 窗口（与出网客户端工厂同一套 GuardedDialContext）。
		// 但只有直连 transport 才能替换 DialContext：配置了 HTTP/SOCKS 代理时 DialContext 拨的是
		// 本机/局域网代理地址，换成 GuardedDialContext 会把代理自己当私网目标拦掉（市场图标全 404）；
		// 自定义 transport（智能路由等）自带代理策略，也原样保留。目标主机安全由首轮 CheckURLHost +
		// CheckRedirect 逐跳复核负责。
		if base, ok := client.Transport.(*http.Transport); ok && base != nil {
			tr := base.Clone()
			if base.Proxy == nil {
				tr.DialContext = network.GuardedDialContext
			}
			guarded.Transport = tr
		} else if client.Transport == nil {
			tr := http.DefaultTransport.(*http.Transport).Clone()
			tr.DialContext = network.GuardedDialContext
			guarded.Transport = tr
		}
	}
	guarded.CheckRedirect = func(req *http.Request, via []*http.Request) error {
		if len(via) >= 10 {
			return errors.New("stopped after 10 redirects")
		}
		if req.URL.Scheme != "https" {
			return errors.New("redirect to non-https URL")
		}
		if !injected {
			return network.CheckURLHost(req.Context(), req.URL.String())
		}
		return nil
	}
	client = &guarded

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return nil, "", errPluginIconRemote
	}
	req.Header.Set("User-Agent", "krss-plugin-market")
	resp, err := client.Do(req)
	if err != nil {
		return nil, "", errPluginIconRemote
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode != http.StatusOK {
		return nil, "", errPluginIconRemote
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, pluginIconMaxBytes+1))
	if err != nil || int64(len(body)) > pluginIconMaxBytes {
		return nil, "", errPluginIconRemote
	}
	contentType := iconRemoteContentType(resp.Header.Get("Content-Type"), body)
	if contentType == "" {
		return nil, "", errPluginIconRemote
	}
	return body, contentType, nil
}

// iconRemoteContentType 按响应头判定图片类型；缺省 / octet-stream 时按内容嗅探 SVG。
// 非 image/* 且不像 SVG 的一律拒绝。
func iconRemoteContentType(header string, body []byte) string {
	ct := strings.ToLower(strings.TrimSpace(strings.Split(header, ";")[0]))
	if strings.HasPrefix(ct, "image/") {
		return ct
	}
	if looksLikeSVG(body) {
		return "image/svg+xml"
	}
	return ""
}

// looksLikeSVG 粗判字节是否为 SVG 文本（去掉前导空白 / BOM / 注释后以 <svg 开头）。
func looksLikeSVG(body []byte) bool {
	trimmed := strings.TrimLeft(string(body), " \t\r\n\xef\xbb\xbf")
	return strings.HasPrefix(strings.ToLower(trimmed), "<svg")
}
