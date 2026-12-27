package service

import (
	"strings"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
)

// 内容类型视图 scope（scope_type='view'）：
//
// 范围 → 视图 指的是视图切换器里的内容类型视图（文章/图片/通知/社交媒体/视频/播客），
// 不是保存的筛选视图（智能文件夹）。判定语义 = 条目所属订阅的内容类型属于所选视图类型。
//
// 存储：filters.scope_view 保存内置内容类型 key（article/picture/...），
// 或 `plugin:<plugin>:<id>`（插件注册的声明式视图且 query.types 能映射到内容类型；
// 映射不到内容类型的插件视图（custom / 空 types）不会出现在前端选择器，后端也拒绝）。

var scopeViewContentTypeSet = map[string]struct{}{
	"article":      {},
	"picture":      {},
	"notification": {},
	"social":       {},
	"video":        {},
	// podcast 内容类型由 feat/podcast-support 引入；这里预先接受，合并后选择器会自动列出。
	"podcast": {},
}

// scopeViewContentTypes 解析内容类型视图 key 对应的内容类型集合。
// 内置 key 直接返回自身；插件视图需要启用中的声明式视图且 query.types 非空；无法映射返回 nil。
func scopeViewContentTypes(key string, registry *plugin.Registry) []string {
	key = strings.TrimSpace(key)
	if key == "" {
		return nil
	}
	if _, ok := scopeViewContentTypeSet[key]; ok {
		return []string{key}
	}
	pluginID, viewID, ok := parsePluginScopeViewKey(key)
	if !ok || registry == nil {
		return nil
	}
	for _, view := range registry.AllViews() {
		if view.Plugin != pluginID || view.ID != viewID {
			continue
		}
		if view.Kind != plugin.ViewKindDeclarative || view.Query == nil {
			return nil
		}
		return normalizeViewContentTypes(view.Query.Types)
	}
	return nil
}

func parsePluginScopeViewKey(key string) (pluginID, viewID string, ok bool) {
	parts := strings.SplitN(strings.TrimSpace(key), ":", 3)
	if len(parts) != 3 || parts[0] != "plugin" || parts[1] == "" || parts[2] == "" {
		return "", "", false
	}
	return parts[1], parts[2], true
}

// isScopeViewKeySyntax 只校验语法（内置 key 或 plugin:... 形态）；插件是否存在/可映射由服务层校验。
func isScopeViewKeySyntax(key string) bool {
	key = strings.TrimSpace(key)
	if key == "" {
		return false
	}
	if _, ok := scopeViewContentTypeSet[key]; ok {
		return true
	}
	_, _, ok := parsePluginScopeViewKey(key)
	return ok
}

// validScopeViewKey 校验 selected 内容类型视图是否可用（内置或启用中的可映射插件视图）。
func validScopeViewKey(key string, registry *plugin.Registry) bool {
	return len(scopeViewContentTypes(key, registry)) > 0
}

// scopeViewMatches 判断订阅内容类型是否属于所选内容类型视图。
func scopeViewMatches(key, feedType string, registry *plugin.Registry) bool {
	for _, contentType := range scopeViewContentTypes(key, registry) {
		if contentType == feedType {
			return true
		}
	}
	return false
}

// scopeMatchesFilter 判断规则范围是否覆盖这个订阅（含内容类型视图；插件视图按注册表映射）。
func scopeMatchesFilter(filter model.Filter, feed model.Feed, registry *plugin.Registry) bool {
	return scopeMatches(filter.ScopeType, filter.ScopeID, filter.ScopeIDs, filter.ScopeView, feed, registry)
}

func scopeMatches(scopeType string, scopeID *int64, scopeIDs []int64, scopeView string, feed model.Feed, registry *plugin.Registry) bool {
	switch scopeType {
	case model.FilterScopeFeed:
		// 多选订阅优先：集合里命中即可（用户 11-16）；没多选时沿用单个 scope_id
		if len(scopeIDs) > 0 {
			for _, id := range scopeIDs {
				if id == feed.ID {
					return true
				}
			}
			return false
		}
		return scopeID != nil && *scopeID == feed.ID
	case model.FilterScopeFolder:
		// 多选文件夹：集合里命中即可（与多选订阅同理）；没多选时沿用单个 scope_id
		if len(scopeIDs) > 0 {
			if feed.FolderID == nil {
				return false
			}
			for _, id := range scopeIDs {
				if id == *feed.FolderID {
					return true
				}
			}
			return false
		}
		return scopeID != nil && feed.FolderID != nil && *scopeID == *feed.FolderID
	case model.FilterScopeView:
		return scopeViewMatches(scopeView, feed.Type, registry)
	default:
		return true
	}
}

// ScopeMatches 兼容旧调用：仅覆盖内置内容类型视图（插件视图需要注册表，走 scopeMatchesFilter）。
func ScopeMatches(filter model.Filter, feed model.Feed) bool {
	return scopeMatchesFilter(filter, feed, nil)
}
