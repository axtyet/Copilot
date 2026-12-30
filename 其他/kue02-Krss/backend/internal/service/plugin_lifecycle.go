package service

import (
	"context"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/pkg/logger"
)

// 插件生命周期钩子（install / upgrade / enable / disable / uninstall）的宿主派发。
//
// 设计要点：
//   - 版本记录存在 settings 表内部键 plugin-lifecycle.<id>（刻意避开 plugin.<id>.* 命名空间，
//     既不污染插件设置表单 / 导出，也不被卸载清理的 settingsPrefix 前缀误伤；卸载时手动清）；
//   - 首次启用 = install（Krss 在用户启用并授权之前不会运行插件代码）；
//     版本变化后启用 = upgrade{FromVersion,ToVersion}；同版本再次启用 = enable；
//   - disable / uninstall 在进程仍在运行时派发（卸载停用态插件不会把进程拉起来跑钩子）；
//   - 错误只记 warning，不阻断启停/卸载；单个钩子有超时，且与请求 ctx 的取消解耦
//     （请求断开不应留下只跑一半的 disable 清理）。

const (
	lifecycleVersionPrefix = "plugin-lifecycle."
	lifecycleHookTimeout   = 10 * time.Second
	lifecycleStopTimeout   = 5 * time.Second
)

// lifecycleVersion 读取某插件上次完成生命周期派发时记录的版本（空 = 没有记录 / 没接设置仓储）。
func (s *pluginService) lifecycleVersion(ctx context.Context, pluginID string) string {
	if s.settings == nil {
		return ""
	}
	st, err := s.settings.Get(ctx, lifecycleVersionPrefix+pluginID)
	if err != nil || st == nil {
		return ""
	}
	return strings.TrimSpace(st.Value)
}

func (s *pluginService) setLifecycleVersion(ctx context.Context, pluginID, version string) {
	if s.settings == nil {
		return
	}
	if err := s.settings.Set(ctx, lifecycleVersionPrefix+pluginID, strings.TrimSpace(version)); err != nil {
		logger.Warn("plugin lifecycle version persist failed",
			"module", "service", "action", "lifecycle", "resource", "plugin", "result", "failed",
			"plugin_id", pluginID, "error", err)
	}
}

func (s *pluginService) clearLifecycleVersion(ctx context.Context, pluginID string) {
	if s.settings == nil {
		return
	}
	if err := s.settings.Delete(ctx, lifecycleVersionPrefix+pluginID); err != nil {
		logger.Warn("plugin lifecycle version clear failed",
			"module", "service", "action", "lifecycle", "resource", "plugin", "result", "failed",
			"plugin_id", pluginID, "error", err)
	}
}

// lifecyclePluginVersion 生命周期判定用的版本号：外部插件以磁盘 manifest 为准（宿主信任边界），
// 内置插件用注册表 Meta.Version；找不到返回空串。
func (s *pluginService) lifecyclePluginVersion(ctx context.Context, pluginID string) string {
	if s.host != nil {
		for _, m := range s.host.DeclaredManifests() {
			if m.ID == pluginID {
				return strings.TrimSpace(m.Version)
			}
		}
	}
	if meta, ok := s.registry.Meta(pluginID); ok {
		return strings.TrimSpace(meta.Version)
	}
	return ""
}

// dispatchLifecycle 调一次插件的生命周期钩子（实现 LifecycleHandler 的插件；含外部插件 remote 适配器）。
// 未实现 / 进程不在（已停用卸载）/ 调用失败都只记日志不返回错误。
func (s *pluginService) dispatchLifecycle(ctx context.Context, pluginID string, ev plugin.LifecycleEvent, timeout time.Duration) {
	handler, ok := s.registry.LookupLifecycleHandler(pluginID)
	if !ok {
		return
	}
	if timeout <= 0 {
		timeout = lifecycleHookTimeout
	}
	ev.PluginID = pluginID
	callCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), timeout)
	defer cancel()
	if err := handler.HandleLifecycle(callCtx, ev); err != nil {
		logger.Warn("plugin lifecycle hook failed",
			"module", "service", "action", "lifecycle", "resource", "plugin", "result", "failed",
			"plugin_id", pluginID, "event", ev.Event, "error", err)
	}
}

// dispatchLifecycleOnEnable 插件刚完成启用（注册表已启用、进程已就绪）后判定并派发生命周期事件。
// 先记账再派发：钩子失败不重试，避免每次启用都重复跑迁移逻辑。
func (s *pluginService) dispatchLifecycleOnEnable(ctx context.Context, pluginID string) {
	current := s.lifecyclePluginVersion(ctx, pluginID)
	stored := s.lifecycleVersion(ctx, pluginID)
	ev := plugin.LifecycleEvent{ToVersion: current}
	switch {
	case stored == "":
		ev.Event = plugin.LifecycleEventInstall
		s.setLifecycleVersion(ctx, pluginID, current)
	case stored != current:
		ev.Event = plugin.LifecycleEventUpgrade
		ev.FromVersion = stored
		s.setLifecycleVersion(ctx, pluginID, current)
	default:
		ev.Event = plugin.LifecycleEventEnable
	}
	s.dispatchLifecycle(ctx, pluginID, ev, lifecycleHookTimeout)
}

// findCatalogItem 在清单快照里按 id 找一项。
func findCatalogItem(items []plugin.CatalogItem, id string) (plugin.CatalogItem, bool) {
	for _, it := range items {
		if it.ID == id {
			return it, true
		}
	}
	return plugin.CatalogItem{}, false
}
