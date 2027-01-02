package service

import (
	"context"
	"errors"
	"strings"

	"github.com/kue02/krss/sdk/plugin"
)

// 收藏来源扩展点宿主侧（favorites.sync / favorites.write）。
//
// 注册表枚举 + 授权门禁都在这里；收藏来源全部由插件提供，宿主只做存取与桥接派发。
// 来源在仓储里的 source 列值 = `<pluginId>.<sourceId>`。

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

// favoriteProvider 按仓储 source 列值取插件来源，并校验 favorites.sync / favorites.write 门禁。
// 返回 provider / desc / pluginID；未命中返回 ErrFavoriteSourceUnknown。
func (s *pluginService) favoriteProvider(ctx context.Context, sourceKey string, perm string) (plugin.FavoriteSourceProvider, plugin.FavoriteSourceDescriptor, string, error) {
	provider, desc, pluginID, ok := s.lookupFavoriteSourceByKey(sourceKey)
	if !ok {
		return nil, plugin.FavoriteSourceDescriptor{}, "", ErrFavoriteSourceUnknown
	}
	if _, _, err := s.hostPermission(ctx, pluginID, perm); err != nil {
		return nil, plugin.FavoriteSourceDescriptor{}, "", err
	}
	return provider, desc, pluginID, nil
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
	return s.FavoritePullAccount(ctx, sourceKey, "", cursor)
}

// FavoritePullAccount 按账号分页拉取某插件来源收藏；accountID 为空 = 当前选中 / 默认账号。
func (s *pluginService) FavoritePullAccount(ctx context.Context, sourceKey, accountID, cursor string) (plugin.FavoriteList, error) {
	provider, desc, _, err := s.favoriteProvider(ctx, sourceKey, plugin.PermissionFavoritesSync)
	if err != nil {
		return plugin.FavoriteList{}, err
	}
	list, err := provider.PullFavorites(ctx, plugin.FavoritePullRequest{
		SourceID:  desc.ID,
		AccountID: strings.TrimSpace(accountID),
		Cursor:    cursor,
	})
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
	provider, desc, _, err := s.favoriteProvider(ctx, sourceKey, plugin.PermissionFavoritesWrite)
	if err != nil {
		return err
	}
	// 插件收到的 sourceID / ref.SourceID 都是它自己声明的描述符 ID，不带宿主前缀。
	ref.SourceID = desc.ID
	return provider.RemoveFavorite(ctx, desc.ID, ref)
}

// FavoriteScopes 列收藏夹 / 列表范围（可选能力；插件未实现回 ErrPluginCapabilityUnknown）。
func (s *pluginService) FavoriteScopes(ctx context.Context, sourceKey, accountID string) (plugin.FavoriteScopeList, error) {
	provider, desc, _, err := s.favoriteProvider(ctx, sourceKey, plugin.PermissionFavoritesSync)
	if err != nil {
		return plugin.FavoriteScopeList{}, err
	}
	sp, ok := provider.(plugin.FavoriteScopeProvider)
	if !ok {
		return plugin.FavoriteScopeList{}, ErrPluginCapabilityUnknown
	}
	list, err := sp.FavoriteScopes(ctx, plugin.FavoriteScopeRequest{SourceID: desc.ID, AccountID: strings.TrimSpace(accountID)})
	if err != nil {
		return plugin.FavoriteScopeList{}, err
	}
	if list.Scopes == nil {
		list.Scopes = []plugin.FavoriteScopeDesc{}
	}
	return list, nil
}

// FavoriteScopePage 拉某范围某一页。
func (s *pluginService) FavoriteScopePage(ctx context.Context, sourceKey, accountID, scopeKey, cursor, meta string) (plugin.FavoriteScopePage, error) {
	provider, desc, _, err := s.favoriteProvider(ctx, sourceKey, plugin.PermissionFavoritesSync)
	if err != nil {
		return plugin.FavoriteScopePage{}, err
	}
	sp, ok := provider.(plugin.FavoriteScopeProvider)
	if !ok {
		return plugin.FavoriteScopePage{}, ErrPluginCapabilityUnknown
	}
	page, err := sp.PullFavoriteScope(ctx, plugin.FavoriteScopePullRequest{
		SourceID:  desc.ID,
		AccountID: strings.TrimSpace(accountID),
		ScopeKey:  scopeKey,
		Cursor:    cursor,
		Meta:      meta,
	})
	if err != nil {
		return plugin.FavoriteScopePage{}, err
	}
	if page.Items == nil {
		page.Items = []plugin.FavoriteItem{}
	}
	return page, nil
}

// FavoriteContent 解析详情正文 / 音频（可选能力）。
func (s *pluginService) FavoriteContent(ctx context.Context, sourceKey, accountID, itemID, url string) (plugin.FavoriteContent, error) {
	provider, desc, _, err := s.favoriteProvider(ctx, sourceKey, plugin.PermissionFavoritesSync)
	if err != nil {
		return plugin.FavoriteContent{}, err
	}
	cp, ok := provider.(plugin.FavoriteContentProvider)
	if !ok {
		return plugin.FavoriteContent{}, ErrPluginCapabilityUnknown
	}
	return cp.ResolveFavoriteContent(ctx, plugin.FavoriteContentRequest{
		SourceID:  desc.ID,
		AccountID: strings.TrimSpace(accountID),
		ItemID:    itemID,
		URL:       url,
	})
}

// ParsePublicAccount 解析公开主页账号（favorites.write 门禁）。
func (s *pluginService) ParsePublicAccount(ctx context.Context, sourceKey, input, label string) (plugin.FavoritePublicAccountSpec, error) {
	provider, desc, _, err := s.favoriteProvider(ctx, sourceKey, plugin.PermissionFavoritesWrite)
	if err != nil {
		return plugin.FavoritePublicAccountSpec{}, err
	}
	pp, ok := provider.(plugin.FavoritePublicAccountProvider)
	if !ok {
		return plugin.FavoritePublicAccountSpec{}, ErrPluginCapabilityUnknown
	}
	return pp.ParseFavoritePublicAccount(ctx, desc.ID, strings.TrimSpace(input), strings.TrimSpace(label))
}

// RefreshPublicAccount 刷新公开主页资料（favorites.sync 门禁）。
func (s *pluginService) RefreshPublicAccount(ctx context.Context, sourceKey string, account plugin.FavoritePublicAccountSpec) (plugin.FavoritePublicAccountSpec, error) {
	provider, desc, _, err := s.favoriteProvider(ctx, sourceKey, plugin.PermissionFavoritesSync)
	if err != nil {
		return plugin.FavoritePublicAccountSpec{}, err
	}
	pp, ok := provider.(plugin.FavoritePublicAccountProvider)
	if !ok {
		return plugin.FavoritePublicAccountSpec{}, ErrPluginCapabilityUnknown
	}
	return pp.RefreshFavoritePublicAccount(ctx, desc.ID, account)
}

// FetchPublicAccount 拉取公开主页条目（favorites.sync 门禁）。
func (s *pluginService) FetchPublicAccount(ctx context.Context, sourceKey string, account plugin.FavoritePublicAccountSpec) (plugin.FavoriteList, error) {
	provider, desc, _, err := s.favoriteProvider(ctx, sourceKey, plugin.PermissionFavoritesSync)
	if err != nil {
		return plugin.FavoriteList{}, err
	}
	pp, ok := provider.(plugin.FavoritePublicAccountProvider)
	if !ok {
		return plugin.FavoriteList{}, ErrPluginCapabilityUnknown
	}
	list, err := pp.FetchFavoritePublicAccount(ctx, desc.ID, account)
	if err != nil {
		return plugin.FavoriteList{}, err
	}
	if list.Items == nil {
		list.Items = []plugin.FavoriteItem{}
	}
	return list, nil
}

// isPluginFavoriteSource 判断一个仓储 source 列值是否归属某插件来源（供旧收藏链路分流）。
func isPluginFavoriteSource(source string) bool {
	return strings.Contains(source, ".")
}

// ErrPluginFavoriteSourceUnavailable 桥接未装配（部署没接插件扩展）。
var ErrPluginFavoriteSourceUnavailable = errors.New("插件收藏来源扩展未装配")
