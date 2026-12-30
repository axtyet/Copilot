package service

import (
	"context"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
)

// 收藏链路里对「插件来源」的分流（与内置 cookie 来源同一份仓储）。
//
// 桥接未装配（pluginExtBridge() == nil）时本文件全部落空：行为与既有版本零变化。
// 插件来源在仓储 source 列值 = `<pluginId>.<sourceId>`（见 plugin_favorite_source.go）。

// pluginExtFavoriteSources 桥接当前可用的插件收藏来源（未装配返回空）。
func (s *favoriteService) pluginExtFavoriteSources(ctx context.Context) []plugin.FavoriteSourceEntry {
	bridge := pluginExtBridge()
	if bridge == nil {
		return nil
	}
	return bridge.FavoriteSources(ctx)
}

// pluginExtStatus 追加插件来源的状态行（未装配 / 无插件来源时为空）。
func (s *favoriteService) pluginExtStatus(ctx context.Context, counts map[string]int64) []FavoriteSourceStatus {
	bridge := pluginExtBridge()
	if bridge == nil {
		return nil
	}
	entries := bridge.FavoriteSources(ctx)
	out := make([]FavoriteSourceStatus, 0, len(entries))
	for _, entry := range entries {
		sourceKey := pluginFavoriteSourceKey(entry.PluginID, entry.Desc.ID)
		out = append(out, FavoriteSourceStatus{
			Source:      sourceKey,
			PluginID:    entry.PluginID,
			SourceID:    entry.Desc.ID,
			Name:        entry.Desc.Label,
			Configured:  true,
			Count:       counts[sourceKey],
			CookieCount: 0,
		})
	}
	return out
}

// syncPluginSource 同步一个插件来源：分页拉全量 → 入库 → 清掉本次未返回的旧条目。
func (s *favoriteService) syncPluginSource(ctx context.Context, sourceKey string) FavoriteSyncResult {
	bridge := pluginExtBridge()
	if bridge == nil {
		return FavoriteSyncResult{Source: sourceKey, Error: "插件收藏扩展未装配"}
	}
	var keepIDs []string
	added, updated := 0, 0
	cursor := ""
	for {
		list, err := bridge.FavoritePull(ctx, sourceKey, cursor)
		if err != nil {
			return FavoriteSyncResult{Source: sourceKey, Error: err.Error()}
		}
		items := make([]model.Favorite, 0, len(list.Items))
		for _, item := range list.Items {
			items = append(items, pluginFavoriteToModel(sourceKey, item))
			keepIDs = append(keepIDs, item.ID)
		}
		if len(items) > 0 {
			if err := s.repo.UpsertMany(ctx, items); err != nil {
				return FavoriteSyncResult{Source: sourceKey, Error: err.Error()}
			}
			added += len(items)
		}
		if list.Done || list.NextCursor == "" {
			break
		}
		cursor = list.NextCursor
	}
	// 本次成功拉完才清理平台侧已取消收藏的条目（截断 / 报错时不删，避免误清）。
	removed, err := s.repo.DeleteMissing(ctx, sourceKey, keepIDs)
	if err != nil {
		return FavoriteSyncResult{Source: sourceKey, Error: err.Error()}
	}
	return FavoriteSyncResult{
		Source:  sourceKey,
		Added:   added,
		Updated: updated,
		Removed: int(removed),
		Total:   len(keepIDs),
	}
}

// removePluginFavorite 经桥接取消插件来源收藏，成功后删本地记录。
func (s *favoriteService) removePluginFavorite(ctx context.Context, fav model.Favorite) error {
	bridge := pluginExtBridge()
	if bridge == nil {
		return ErrPluginFavoriteSourceUnavailable
	}
	ref := plugin.FavoriteRef{
		SourceID: fav.Source,
		ItemID:   fav.SourceItemID,
		URL:      fav.URL,
	}
	if err := bridge.FavoriteRemove(ctx, fav.Source, ref); err != nil {
		return err
	}
	return s.repo.Delete(ctx, fav.ID)
}

// pluginFavoriteToModel 把 SDK 收藏条目投影成仓储模型。
func pluginFavoriteToModel(sourceKey string, item plugin.FavoriteItem) model.Favorite {
	fav := model.Favorite{
		Source:       sourceKey,
		SourceItemID: item.ID,
		Title:        item.Title,
		URL:          item.URL,
		Author:       item.Author,
		CoverURL:     item.ImageURL,
		Summary:      item.Summary,
		Folder:       item.FeedTitle,
		Kind:         model.ClassifyFavoriteKind(sourceKey, item.URL, item.Title, item.Summary),
		KindSource:   model.FavoriteKindSourceAuto,
	}
	if item.PublishedAt != "" {
		if t, err := time.Parse(time.RFC3339, item.PublishedAt); err == nil {
			fav.PublishedAt = &t
		}
	}
	return fav
}
