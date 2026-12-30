// 远程访问（Cloudflare 隧道 / Tailscale）插件聚合服务。
//
// 把所有声明了 remote.access 权限的插件条目聚合成一份清单：每条带启停位、授权位与当前
// 隧道状态。状态来自插件实现的 RemoteAccessProvider（内置轨直接类型断言；外部轨走 SDK
// /remote-access RPC），单条调用 1–2s 超时、panic 兜住，失败只把该条降级为 error，不阻塞
// 其它插件。Message / Endpoints 由插件自行保证不含 token 等凭据（SDK 契约红线）。

package service

import (
	"context"
	"fmt"
	"sort"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
)

// remoteAccessCallTimeout 单次插件远程访问状态调用超时（SDK 契约：宿主单次调用 1–2s）。
// var 便于测试收窄；生产保持 1.5s。
var remoteAccessCallTimeout = 1500 * time.Millisecond

// 状态枚举：SDK 的 6 个状态原样透传，另加宿主侧两个聚合态。
const (
	// remoteAccessStateDisabled 插件未启用（不查隧道状态）。
	remoteAccessStateDisabled = "disabled"
	// remoteAccessStateUnauthorized 插件已启用但未获 remote.access 授权。
	remoteAccessStateUnauthorized = "unauthorized"
)

// RemoteAccessItem 一个声明了 remote.access 的插件及其远程访问状态（前端冻结契约，字段名勿改）。
type RemoteAccessItem struct {
	PluginID    string                        `json:"pluginId"`
	Name        string                        `json:"name"`
	Description string                        `json:"description"`
	Version     string                        `json:"version,omitempty"`
	Enabled     bool                          `json:"enabled"`
	Granted     bool                          `json:"granted"`
	State       string                        `json:"state"`
	Message     string                        `json:"message,omitempty"`
	Error       string                        `json:"error,omitempty"`
	Endpoints   []plugin.RemoteAccessEndpoint `json:"endpoints"`
}

// RemoteAccessListResult 远程访问清单响应体。
type RemoteAccessListResult struct {
	Items []RemoteAccessItem `json:"items"`
}

// RemoteAccessList 聚合全部声明 remote.access 的插件条目，按 pluginId 稳定排序。
func (s *pluginService) RemoteAccessList(ctx context.Context) (RemoteAccessListResult, error) {
	items := make(map[string]RemoteAccessItem)

	// 先取注册表（内置轨 + 已启用的外部轨适配器）：权限以 Meta.Permissions 为准。
	seen := make(map[string]bool)
	for _, meta := range s.registry.Plugins() {
		if !declaresPermission(meta.Permissions, plugin.PermissionRemoteAccess) {
			continue
		}
		s.appendRemoteAccessItem(ctx, items, meta, meta.Builtin)
		seen[meta.ID] = true
	}

	// 外部插件以磁盘 plugin.json 为准（停用壳在注册表里不带 permissions）；注册表已有条目
	// （上面已收）不再重复。
	if s.host != nil {
		for _, manifest := range s.host.DeclaredManifests() {
			if seen[manifest.ID] {
				continue
			}
			if !declaresPermission(manifest.Permissions, plugin.PermissionRemoteAccess) {
				continue
			}
			meta := plugin.Meta{
				ID:          manifest.ID,
				Name:        manifest.Name,
				Description: manifest.Description,
				Version:     manifest.Version,
				Permissions: manifest.Permissions,
				Builtin:     false,
			}
			s.appendRemoteAccessItem(ctx, items, meta, false)
		}
	}

	out := make([]RemoteAccessItem, 0, len(items))
	for _, item := range items {
		out = append(out, item)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].PluginID < out[j].PluginID })
	return RemoteAccessListResult{Items: out}, nil
}

// appendRemoteAccessItem 按启停 / 授权门禁算出条目状态，写进聚合 map（按 pluginId 去重）。
func (s *pluginService) appendRemoteAccessItem(ctx context.Context, dst map[string]RemoteAccessItem, meta plugin.Meta, builtin bool) {
	enabled := s.registry.Enabled(meta.ID)
	granted := s.remoteAccessGranted(ctx, meta.ID, builtin)
	item := RemoteAccessItem{
		PluginID:    meta.ID,
		Name:        meta.Name,
		Description: meta.Description,
		Version:     meta.Version,
		Enabled:     enabled,
		Granted:     granted,
		Endpoints:   []plugin.RemoteAccessEndpoint{},
	}
	switch {
	case !enabled:
		item.State = remoteAccessStateDisabled
		item.Message = "插件未启用，远程访问不可用"
	case !granted:
		item.State = remoteAccessStateUnauthorized
		item.Message = "插件尚未获得远程访问权限授权，请到插件页授权后再启用"
	default:
		s.fillRemoteAccessStatus(ctx, &item)
	}
	dst[item.PluginID] = item
}

// remoteAccessGranted 判断该插件是否已获 remote.access 授权：
//   - 内置插件：随二进制分发，视为已授权；
//   - 无授权仓储（s.grants == nil）：沿用既有「声明即放行」口径；
//   - 其余：plugin_grants 里有 capability=remote.access 授权行才算已授权；读仓储失败按未授权保守处理。
func (s *pluginService) remoteAccessGranted(ctx context.Context, pluginID string, builtin bool) bool {
	if builtin {
		return true
	}
	if s.grants == nil {
		return true
	}
	rows, err := s.grants.List(ctx, pluginID)
	if err != nil {
		logger.Warn("读插件授权失败，remote.access 按未授权保守处理",
			"module", "service", "action", "remote_access", "resource", "plugin", "plugin_id", pluginID, "error", err)
		return false
	}
	for _, row := range rows {
		if row.Kind == repository.PluginGrantKindCapability &&
			strings.TrimSpace(row.Value) == plugin.PermissionRemoteAccess {
			return true
		}
	}
	return false
}

// fillRemoteAccessStatus 向已启用、已授权的插件查询隧道状态；超时 / 失败 / 无 provider / panic
// 都只把该条降级为 error，不抛出、不阻塞其它插件。
func (s *pluginService) fillRemoteAccessStatus(ctx context.Context, item *RemoteAccessItem) {
	p, ok := s.registry.Lookup(item.PluginID)
	if !ok {
		item.State = plugin.RemoteAccessStateError
		item.Error = "插件未在注册表中"
		return
	}
	provider, ok := p.(plugin.RemoteAccessProvider)
	if !ok {
		item.State = plugin.RemoteAccessStateError
		item.Error = "插件未实现远程访问接口"
		return
	}

	callCtx, cancel := context.WithTimeout(ctx, remoteAccessCallTimeout)
	defer cancel()

	var status plugin.RemoteAccessStatus
	func() {
		defer func() {
			if r := recover(); r != nil {
				item.State = plugin.RemoteAccessStateError
				item.Error = fmt.Sprintf("插件 panic: %v", r)
			}
		}()
		status = provider.RemoteAccess(callCtx)
	}()
	if item.Error != "" {
		return // panic 已降级，不再覆盖
	}

	if strings.TrimSpace(status.State) == "" {
		item.State = plugin.RemoteAccessStateError
		item.Message = status.Message
		item.Error = "插件返回了空状态"
		return
	}
	item.State = status.State
	item.Message = status.Message
	if len(status.Endpoints) > 0 {
		item.Endpoints = status.Endpoints
	}
}
