package service

import (
	"context"
	"fmt"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/plugin"
)

// 匿名公开只读路由（public:http 通用能力）：
//
// 插件在 manifest.publicRoutes 声明前缀，实现 PublicHTTPProvider（外部插件即 SDK 的 POST /public）。
// 宿主在 JWT 与静态资源兜底之前按「启用 + 已授权 public:http」动态匹配前缀并转发，
// 统一做限流 / 安全头 / 超时 / 响应大小上限（handler 负责限流与安全头，本文件负责匹配与转发）。
// 这里不包含任何具体插件的特判。

const (
	pluginPublicTimeout         = 10 * time.Second
	pluginPublicMaxResponseBody = 4 << 20 // 4MiB
)

// PluginPublicRouteMatch 当前请求路径匹配到的公开路由（Prefix 为命中的规范化前缀）。
type PluginPublicRouteMatch struct {
	PluginID string
	Prefix   string
}

// MatchPublicRoute 按当前注册表里全部插件（含停用壳）的 manifest.publicRoutes 匹配路径。
// 返回命中的插件 id 与最长前缀；未命中返回 false（调用方继续走 JWT/静态兜底）。
// 停用 / 未授权插件也要命中：这样禁用插件后 /share/* 返回 404/403，而不是落进 SPA 200。
func (s *pluginService) MatchPublicRoute(path string) (PluginPublicRouteMatch, bool) {
	if s == nil || s.registry == nil || path == "" || !strings.HasPrefix(path, "/") {
		return PluginPublicRouteMatch{}, false
	}
	var best PluginPublicRouteMatch
	bestLen := -1
	for _, item := range s.registry.Catalog() {
		for _, route := range item.PublicRoutes {
			prefix, err := plugin.NormalizePublicPrefix(route.Prefix)
			if err != nil {
				continue
			}
			if !plugin.PublicRouteMatches(prefix, path) || len(prefix) <= bestLen {
				continue
			}
			best = PluginPublicRouteMatch{PluginID: item.ID, Prefix: prefix}
			bestLen = len(prefix)
		}
	}
	return best, bestLen >= 0
}

// ServePublic 校验「插件存在 + 已启用 + 已授权 public:http + 实现 PublicHTTPProvider」后转发请求。
// 超时与响应体上限在这里统一收紧；返回插件原始响应，安全头/限流由 handler 统一加。
func (s *pluginService) ServePublic(ctx context.Context, pluginID string, req plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error) {
	meta, ok := s.registry.Meta(pluginID)
	if !ok {
		return plugin.PublicHTTPResponse{}, ErrPluginNotFound
	}
	if !s.registry.Enabled(pluginID) {
		return plugin.PublicHTTPResponse{}, ErrPluginDisabled
	}
	effective := s.effectivePermissions(ctx, meta)
	if !permissionAllowed(effective, plugin.PermissionPublicHTTP) {
		return plugin.PublicHTTPResponse{}, fmt.Errorf("%w: %s", ErrPluginCapabilityNotGranted, plugin.PermissionPublicHTTP)
	}
	p, ok := s.registry.Lookup(pluginID)
	if !ok {
		return plugin.PublicHTTPResponse{}, ErrPluginNotFound
	}
	if reporter, ok := p.(plugin.CapabilityReporter); ok && !reporter.ReportsCapability(plugin.CapabilityPublicHTTP) {
		return plugin.PublicHTTPResponse{}, ErrPluginPublicHTTPUnsupported
	}
	provider, ok := p.(plugin.PublicHTTPProvider)
	if !ok {
		return plugin.PublicHTTPResponse{}, ErrPluginPublicHTTPUnsupported
	}
	callCtx, cancel := context.WithTimeout(ctx, pluginPublicTimeout)
	defer cancel()
	resp, err := provider.ServePublic(callCtx, req)
	if err != nil {
		return plugin.PublicHTTPResponse{}, err
	}
	if len(resp.Body) > pluginPublicMaxResponseBody {
		return plugin.PublicHTTPResponse{}, ErrPluginPublicHTTPResponseTooLarge
	}
	if resp.Status == 0 {
		resp.Status = 200
	}
	if resp.Status < 100 || resp.Status > 599 {
		return plugin.PublicHTTPResponse{}, fmt.Errorf("%w: 插件返回非法状态码 %d", ErrPluginPublicHTTPUnsupported, resp.Status)
	}
	return resp, nil
}
