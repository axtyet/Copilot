package service

import (
	"context"
	"errors"
	"strings"

	"github.com/kue02/krss/sdk/plugin"
)

// 收藏来源扩展点宿主侧（favorites.sync / favorites.write）。
//
// 注册表枚举 + 授权门禁都在这里；内置 cookie 来源（bilibili/zhihu/x）仍走旧 adapter 链路，
// 这里只接插件来源。来源在仓储里的 source 列值 = `<pluginId>.<sourceId>`，与内置 id 不冲突
// （内置 id 不含点号），也不允许覆盖内置 id。

// pluginFavoriteSourceKey 合成仓储 source 列值。
func pluginFavoriteSourceKey(pluginID, sourceID string) string {
	return pluginID + "." + sourceID
}

// lookupFavoriteSourceByKey 按仓储 source 列值反查插件来源提供方。
func (s *pluginService) lookupFavoriteSourceByKey(sourceKey string) (plugin.FavoriteSourceProvider, plugin.FavoriteSourceDescriptor, string, bool) {
	for _, entry := range s.registry.FavoriteSources() {
		if pluginFavoriteSourceKey(entry.PluginID, entry.Desc.ID) != sourceKey {
			continue
		}
		provider, desc, ok := s.registry.LookupFavoriteSource(entry.PluginID, entry.Desc.ID)
		if ok {
			return provider, desc, entry.PluginID, true
		}
	}
	return nil, plugin.FavoriteSourceDescriptor{}, "", false
}

// FavoriteSources 已启用且已获 favorites.sync 授权的插件收藏来源。
func (s *pluginService) FavoriteSources(ctx context.Context) []plugin.FavoriteSourceEntry {
	out := make([]plugin.FavoriteSourceEntry, 0)
	for _, entry := range s.registry.FavoriteSources() {
		if !s.registry.Enabled(entry.PluginID) {
			continue
		}
		meta, ok := s.registry.Meta(entry.PluginID)
		if !ok {
			continue
		}
		if !permissionAllowed(s.effectivePermissions(ctx, meta), plugin.PermissionFavoritesSync) {
			continue
		}
		out = append(out, entry)
	}
	return out
}

// FavoritePull 分页拉取某插件来源收藏（门禁 favorites.sync）。
//
// 注意：仓储 source 列值是宿主合成的 `<pluginId>.<sourceId>`，而 SDK 契约里的
// sourceID 是插件自己声明的描述符 ID —— 调插件时只在边界处把合成 key 还原成 desc.ID。
func (s *pluginService) FavoritePull(ctx context.Context, sourceKey, cursor string) (plugin.FavoriteList, error) {
	provider, desc, pluginID, ok := s.lookupFavoriteSourceByKey(sourceKey)
	if !ok {
		return plugin.FavoriteList{}, ErrFavoriteSourceUnknown
	}
	if _, _, err := s.hostPermission(ctx, pluginID, plugin.PermissionFavoritesSync); err != nil {
		return plugin.FavoriteList{}, err
	}
	list, err := provider.PullFavorites(ctx, desc.ID, cursor)
	if err != nil {
		return plugin.FavoriteList{}, err
	}
	if list.Items == nil {
		list.Items = []plugin.FavoriteItem{}
	}
	return list, nil
}

// FavoriteRemove 取消某插件来源下一条收藏（门禁 favorites.write）。
func (s *pluginService) FavoriteRemove(ctx context.Context, sourceKey string, ref plugin.FavoriteRef) error {
	provider, desc, pluginID, ok := s.lookupFavoriteSourceByKey(sourceKey)
	if !ok {
		return ErrFavoriteSourceUnknown
	}
	if _, _, err := s.hostPermission(ctx, pluginID, plugin.PermissionFavoritesWrite); err != nil {
		return err
	}
	// 插件收到的 sourceID / ref.SourceID 都是它自己声明的描述符 ID，不带宿主前缀。
	ref.SourceID = desc.ID
	return provider.RemoveFavorite(ctx, desc.ID, ref)
}

// isPluginFavoriteSource 判断一个仓储 source 列值是否归属某插件来源（供旧收藏链路分流）。
func isPluginFavoriteSource(source string) bool {
	return strings.Contains(source, ".")
}

// ErrPluginFavoriteSourceUnavailable 桥接未装配（部署没接插件扩展）。
var ErrPluginFavoriteSourceUnavailable = errors.New("插件收藏来源扩展未装配")
