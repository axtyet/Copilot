package network

import (
	"context"
	"net/http"
	"time"
)

// 域名级代理路由（代理作用域 · 迁移 45）。
//
// 一条 http.Client 会被复用于同一个来源的多次请求，但**目标域名可能不同**（图床、CDN、
// 跳转后的站点）。所以不能在建客户端时就把代理钉死，而是把「按域名解析」推迟到每次
// RoundTrip：按 req.URL.Hostname() 问解析器，再按结果取一条 transport。
//
// 解析器由 service 层实现（ProxySourceService.ProxyURLForHost），顺序为
// 域名规则 > 订阅/文件夹 > 全局；返回 ("", true) 表示明确直连。
type RouteProvider interface {
	ProxyURLForHost(ctx context.Context, host string, feedID int64) (string, bool)
}

// 调用方显式代理（插件 manifest 的 network.proxy）：优先级最高，压过域名规则。
// 通过 context 传递，避免 pkg/network 依赖插件包。
type routeOverrideKey struct{}

const (
	ProxyOverrideDirect = "direct"
	ProxyOverrideProxy  = "proxy"
	ProxyOverrideSmart  = "smart"
)

// WithProxyOverride 在请求 context 上声明「这一次调用方显式要求 direct/proxy/smart」。
// 未知值或空串不生效（仍走域名规则）。
func WithProxyOverride(ctx context.Context, mode string) context.Context {
	switch mode {
	case ProxyOverrideDirect, ProxyOverrideProxy, ProxyOverrideSmart:
		return context.WithValue(ctx, routeOverrideKey{}, mode)
	}
	return ctx
}

// RouteTransport 每请求按目标域名选 transport。
type RouteTransport struct {
	factory       *ClientFactory
	provider      RouteProvider
	feedID        int64
	media         bool
	headerTimeout time.Duration // media 专用
	ipStack       string
}

func (f *ClientFactory) newRouteTransport(provider RouteProvider, feedID int64, media bool, headerTimeout time.Duration, ipStack string) *RouteTransport {
	return &RouteTransport{factory: f, provider: provider, feedID: feedID, media: media, headerTimeout: headerTimeout, ipStack: ipStack}
}

func (t *RouteTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	proxyURL, ok := t.resolve(req)
	if !ok {
		// 解析器出错：退回旧的「按订阅/全局」逻辑，别让一次读库失败变成整站不可用。
		proxyURL = t.factory.proxyURLForFeed(req.Context(), t.feedID)
	}
	return t.transport(proxyURL).RoundTrip(req)
}

func (t *RouteTransport) resolve(req *http.Request) (string, bool) {
	if mode, ok := req.Context().Value(routeOverrideKey{}).(string); ok {
		return t.factory.proxyURLForOverride(req.Context(), mode), true
	}
	return t.provider.ProxyURLForHost(req.Context(), req.URL.Hostname(), t.feedID)
}

func (t *RouteTransport) transport(proxyURL string) http.RoundTripper {
	if t.media {
		return t.factory.mediaTransport(proxyURL, t.ipStack, t.headerTimeout)
	}
	return t.factory.newTransport(proxyURL, t.ipStack)
}

// proxyURLForOverride 把调用方显式模式换算成代理 URL（显式模式没有独立节点，统一用全局那套）。
func (f *ClientFactory) proxyURLForOverride(ctx context.Context, mode string) string {
	global := f.proxyProvider.GetProxyURL(ctx)
	switch mode {
	case ProxyOverrideDirect:
		return ""
	case ProxyOverrideProxy:
		return global
	case ProxyOverrideSmart:
		if global == "" {
			return ""
		}
		return smartMarker + global
	default:
		return global
	}
}
