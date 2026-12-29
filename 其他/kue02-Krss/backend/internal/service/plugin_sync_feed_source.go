package service

import (
	"context"
	"strings"
)

// FeedSyncSourceInfo 是 Feed API 里随订阅附带的同步源展示信息（设置订阅表 / 侧栏角标用）。
// label / icon 均从插件/Provider 元信息动态解析，不写死具体同步源插件。
type FeedSyncSourceInfo struct {
	PluginID string `json:"pluginId"`
	Label    string `json:"label,omitempty"`
	Icon     string `json:"icon,omitempty"`
}

// FeedSyncSourceResolver 给 FeedHandler 批量解析订阅归属的同步源展示信息。
type FeedSyncSourceResolver interface {
	FeedSyncSources(ctx context.Context, feedIDs []int64) map[int64]FeedSyncSourceInfo
}

// FeedSyncSources 查询一批订阅映射到的同步源插件，并解析插件显示名与图标。
func (s *syncSourceService) FeedSyncSources(ctx context.Context, feedIDs []int64) map[int64]FeedSyncSourceInfo {
	out := make(map[int64]FeedSyncSourceInfo)
	if s == nil || s.deps.Sync == nil || len(feedIDs) == 0 {
		return out
	}
	for _, feedID := range feedIDs {
		if feedID <= 0 {
			continue
		}
		link, err := s.deps.Sync.GetFeedLinkByFeedID(ctx, feedID)
		if err != nil || link == nil {
			continue
		}
		pluginID := strings.TrimSpace(link.PluginID)
		if pluginID == "" {
			continue
		}
		info := FeedSyncSourceInfo{PluginID: pluginID, Label: pluginID}
		if s.deps.Registry != nil {
			if meta, ok := s.deps.Registry.Meta(pluginID); ok {
				info.Icon = strings.TrimSpace(meta.Icon)
				if name := strings.TrimSpace(meta.Name); name != "" {
					info.Label = name
				}
			}
			for _, entry := range s.deps.Registry.Providers() {
				if entry.PluginID != pluginID || entry.Desc.Kind != SyncSourceProviderKind {
					continue
				}
				if label := strings.TrimSpace(entry.Desc.Label); label != "" {
					info.Label = label
				}
				break
			}
		}
		out[feedID] = info
	}
	return out
}
