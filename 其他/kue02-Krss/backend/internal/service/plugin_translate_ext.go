package service

import (
	"context"
	"sort"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service/ai"
)

// 官方四个免费翻译插件（已整体插件化）在目录里固定排前，顺序与历史默认轮询顺序一致。
var officialTranslatePluginOrder = map[string]int{
	"google-translate":    0,
	"youdao-translate":    1,
	"microsoft-translate": 2,
	"bilibili-translate":  3,
}

// PluginTranslateProviders 实现 PluginTranslateCatalog：列出当前可用的插件翻译通道。
// 可用口径：已启用 + 已声明 translate kind 的 Provider + 已授权 translate.text。
// 未授权 / 未启用 / 插件已卸载都不出现在清单里（设置页与默认通道都据此收敛）。
func (s *pluginService) PluginTranslateProviders(ctx context.Context) []PluginTranslateProvider {
	var official []PluginTranslateProvider
	var rest []PluginTranslateProvider

	for _, e := range s.registry.Providers() {
		if e.Desc.Kind != plugin.ProviderKindTranslate {
			continue
		}
		meta, ok := s.registry.Meta(e.PluginID)
		if !ok {
			continue
		}
		if !permissionAllowed(s.effectivePermissions(ctx, meta), plugin.PermissionTranslateText) {
			continue
		}
		label := e.Desc.Label
		if label == "" {
			label = e.Desc.ID
		}
		item := PluginTranslateProvider{
			PluginID:   e.PluginID,
			ProviderID: e.Desc.ID,
			Label:      label,
			Channel:    ai.MakePluginTranslateChannel(e.PluginID, e.Desc.ID),
		}
		if _, isOfficial := officialTranslatePluginOrder[e.PluginID]; isOfficial {
			official = append(official, item)
		} else {
			rest = append(rest, item)
		}
	}

	sort.SliceStable(official, func(i, j int) bool {
		return officialTranslatePluginOrder[official[i].PluginID] < officialTranslatePluginOrder[official[j].PluginID]
	})
	sort.SliceStable(rest, func(i, j int) bool {
		if rest[i].PluginID != rest[j].PluginID {
			return rest[i].PluginID < rest[j].PluginID
		}
		return rest[i].ProviderID < rest[j].ProviderID
	})

	return append(official, rest...)
}

// EntryFeedID 按条目 ID 反查所属订阅 ID；查不到返回 (0, false)。
// 供插件翻译请求填 feedId（条目级上下文 / 代理解析用）。
func (s *pluginService) EntryFeedID(ctx context.Context, entryID int64) (int64, bool) {
	if entryID <= 0 || s.entries == nil {
		return 0, false
	}
	entry, err := s.entries.GetByID(ctx, entryID)
	if err != nil || entry.FeedID <= 0 {
		return 0, false
	}
	return entry.FeedID, true
}
