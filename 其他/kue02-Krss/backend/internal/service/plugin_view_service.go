package service

import (
	"context"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/pkg/logger"
)

// 56-27 视图聚合（service 侧）。
//
// 只做一件注册表做不了的事：先把「库里说的启停」装进注册表（冷启动后前端直接要视图清单的场景），
// 再让注册表按自家人马清洗 —— 清洗规则（custom 要 ui:custom、kind 兜底、排序、注入 plugin）
// 全在 plugin.Registry.AllViews，不在这儿重复一遍（两处规则一定会漂）。

// Views 全部已启用插件注册的视图。
func (s *pluginService) Views(ctx context.Context) []plugin.View {
	// 与 Contributions 同一条口径：启停位存在库里、只有 Catalog 那条链会装载，
	// 所以「打开页面就要对」的读接口自己补一次（幂等；失败不挡读，退化成注册表默认值并留日志）。
	if s.plugins != nil {
		if err := s.ensureBuiltin(ctx); err != nil {
			logger.Warn("plugin views ensure builtin failed",
				"module", "service", "action", "views", "resource", "plugin", "result", "degraded", "error", err)
		}
	}
	s.ensureExternal(ctx)
	views := s.registry.AllViews()
	if s.grants == nil {
		return views
	}
	// 声明 ≠ 授权（K0 · F3）：视图注入给沙箱 bridge 的 permissions 换成「声明 ∩ 已授权」，
	// bridge 的 can() 门禁按它放行 data / entries:read；没授权的词一个都不给。
	// 裁剪口径与 AreaContributions / Contributions 共用 grantedPermissionWords（不再各抄一遍）；
	// 一次聚合里每个插件只查一次授权仓储（effectivePermissions 每调一次就是一次 s.grants.List）。
	effectives := make(map[string]map[string]bool, len(views))
	for i := range views {
		meta, ok := s.registry.Meta(views[i].Plugin)
		if !ok || meta.Builtin {
			continue
		}
		effective, cached := effectives[meta.ID]
		if !cached {
			effective = s.effectivePermissions(ctx, meta)
			effectives[meta.ID] = effective
		}
		views[i].Permissions = grantedPermissionWords(effective, views[i].Permissions)
	}
	return views
}
