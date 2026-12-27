package service

import (
	"context"
	"sort"
	"strings"
)

// LoginAction 一个已启用、且动作所需能力已授权插件提供的扫码登录动作（收藏页来源登录入口发现用）。
//
// 宿主不认识具体站点：Site 直接来自插件 schema 的 `loginSite`，宿主不做任何站点特判；
// 前端收藏页按 Site 把「扫码登录」入口挂到对应来源卡片。
type LoginAction struct {
	PluginID   string `json:"pluginId"`
	PluginName string `json:"pluginName"`
	Action     string `json:"action"`
	Label      string `json:"label"`
	Site       string `json:"site"`
	PollAction string `json:"pollAction,omitempty"`
}

// LoginActions 全部已启用、且动作所需能力已授权插件提供的扫码登录动作。
//
// 口径：
//   - 只收 SchemaAction.IsLoginAction()（`result=qr` + `loginSite` 非空）的动作；
//   - 停用插件、未满足动作级权限要求、未声明 loginSite 的动作一律不出现；
//   - 宿主零站点硬编码：站点名原样透传插件声明，不在宿主侧枚举 B 站 / 知乎 / 微信等。
func (s *pluginService) LoginActions(ctx context.Context) []LoginAction {
	s.ensureGrantsReady(ctx)

	out := []LoginAction{}
	effectiveCache := map[string]map[string]bool{}
	for _, meta := range s.registry.Plugins() {
		if !s.registry.Enabled(meta.ID) {
			continue
		}
		if meta.Settings == nil {
			continue
		}

		var effective map[string]bool
		if meta.Builtin {
			// 内置插件编译在宿主信任域内，动作级权限要求随声明放行。
			effective = nil
		} else if cached, ok := effectiveCache[meta.ID]; ok {
			effective = cached
		} else {
			effective = s.effectivePermissions(ctx, meta)
			effectiveCache[meta.ID] = effective
		}

		for _, group := range meta.Settings.Groups {
			for _, action := range group.Actions {
				if !action.IsLoginAction() {
					continue
				}
				if !meta.Builtin && !permissionsSatisfiedBy(effective, action.Permissions) {
					continue
				}
				out = append(out, LoginAction{
					PluginID:   meta.ID,
					PluginName: meta.Name,
					Action:     action.ID,
					Label:      action.Label,
					Site:       strings.TrimSpace(action.LoginSite),
					PollAction: action.PollAction,
				})
			}
		}
	}

	sort.Slice(out, func(i, j int) bool {
		if out[i].PluginID != out[j].PluginID {
			return out[i].PluginID < out[j].PluginID
		}
		return out[i].Action < out[j].Action
	})
	return out
}
