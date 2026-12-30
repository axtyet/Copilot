package service

import (
	"context"
	"fmt"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/plugin"
)

// 需鉴权的对外 API 路由（api:http 通用能力）：
//
// 插件在 manifest.apiRoutes 声明前缀，实现 APIHTTPProvider（外部插件即 SDK 的 POST /api）。
// 宿主在静态资源兜底之前按「启用 + 已授权 api:http」动态匹配前缀并把读写请求转发给插件；
// 鉴权（Basic/Bearer/Cookie 等）与业务限流由插件自行处理，宿主统一做按来源限流 / 安全头 /
// 超时（30s）/ 请求体（2MiB）与响应体（16MiB）上限 / 响应头白名单。
// 这里不包含任何具体插件的特判。

const (
	pluginAPITimeout         = 30 * time.Second
	pluginAPIMaxResponseBody = 16 << 20 // 16MiB
)

// PluginAPIRouteMatch 当前请求路径匹配到的 API 路由（Prefix 为命中的规范化前缀）。
type PluginAPIRouteMatch struct {
	PluginID string
	Prefix   string
}

// MatchAPIRoute 按当前注册表里全部插件（含停用壳）的 manifest.apiRoutes 匹配路径。
// 返回命中的插件 id 与最长前缀；未命中返回 false（GET 继续走公开路由/JWT/静态兜底，非 GET 返回 404）。
// 停用 / 未授权插件也要命中：这样禁用插件后其 API 前缀返回 404/403，而不是落进 SPA 200。
func (s *pluginService) MatchAPIRoute(path string) (PluginAPIRouteMatch, bool) {
	if s == nil || s.registry == nil || path == "" || !strings.HasPrefix(path, "/") {
		return PluginAPIRouteMatch{}, false
	}
	var best PluginAPIRouteMatch
	bestLen := -1
	for _, item := range s.registry.Catalog() {
		for _, route := range item.APIRoutes {
			prefix, err := plugin.NormalizeAPIPrefix(route.Prefix)
			if err != nil {
				continue
			}
			if !plugin.APIRouteMatches(prefix, path) || len(prefix) <= bestLen {
				continue
			}
			best = PluginAPIRouteMatch{PluginID: item.ID, Prefix: prefix}
			bestLen = len(prefix)
		}
	}
	return best, bestLen >= 0
}

// ServeAPI 校验「插件存在 + 已启用 + 已授权 api:http + 实现 APIHTTPProvider」后转发请求。
// 超时与响应体上限在这里统一收紧；返回插件原始响应，安全头/限流由 handler 统一加。
func (s *pluginService) ServeAPI(ctx context.Context, pluginID string, req plugin.APIHTTPRequest) (plugin.APIHTTPResponse, error) {
	meta, ok := s.registry.Meta(pluginID)
	if !ok {
		return plugin.APIHTTPResponse{}, ErrPluginNotFound
	}
	if !s.registry.Enabled(pluginID) {
		return plugin.APIHTTPResponse{}, ErrPluginDisabled
	}
	effective := s.effectivePermissions(ctx, meta)
	if !permissionAllowed(effective, plugin.PermissionAPIHTTP) {
		return plugin.APIHTTPResponse{}, fmt.Errorf("%w: %s", ErrPluginCapabilityNotGranted, plugin.PermissionAPIHTTP)
	}
	p, ok := s.registry.Lookup(pluginID)
	if !ok {
		return plugin.APIHTTPResponse{}, ErrPluginNotFound
	}
	if reporter, ok := p.(plugin.CapabilityReporter); ok && !reporter.ReportsCapability(plugin.CapabilityAPIHTTP) {
		return plugin.APIHTTPResponse{}, ErrPluginAPIHTTPUnsupported
	}
	provider, ok := p.(plugin.APIHTTPProvider)
	if !ok {
		return plugin.APIHTTPResponse{}, ErrPluginAPIHTTPUnsupported
	}
	callCtx, cancel := context.WithTimeout(ctx, pluginAPITimeout)
	defer cancel()
	resp, err := provider.ServeAPI(callCtx, req)
	if err != nil {
		return plugin.APIHTTPResponse{}, err
	}
	if len(resp.Body) > pluginAPIMaxResponseBody {
		return plugin.APIHTTPResponse{}, ErrPluginAPIHTTPResponseTooLarge
	}
	if resp.Status == 0 {
		resp.Status = 200
	}
	if resp.Status < 100 || resp.Status > 599 {
		return plugin.APIHTTPResponse{}, fmt.Errorf("%w: 插件返回非法状态码 %d", ErrPluginAPIHTTPUnsupported, resp.Status)
	}
	return resp, nil
}
