package service_test

import (
	"context"
	"errors"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

// fakeFavoriteBridge 收藏来源宿主桥接的测试替身：各能力用闭包注入，未注入的返回未实现。
type fakeFavoriteBridge struct {
	entries []plugin.FavoriteSourceEntry

	pull       func(ctx context.Context, sourceKey, accountID, cursor string) (plugin.FavoriteList, error)
	scopes     func(ctx context.Context, sourceKey, accountID string) (plugin.FavoriteScopeList, error)
	scopePage  func(ctx context.Context, sourceKey, accountID, scopeKey, cursor, meta string) (plugin.FavoriteScopePage, error)
	content    func(ctx context.Context, sourceKey, accountID, itemID, url string) (plugin.FavoriteContent, error)
	parsePub   func(ctx context.Context, sourceKey, input, label string) (plugin.FavoritePublicAccountSpec, error)
	refreshPub func(ctx context.Context, sourceKey string, account plugin.FavoritePublicAccountSpec) (plugin.FavoritePublicAccountSpec, error)
	fetchPub   func(ctx context.Context, sourceKey string, account plugin.FavoritePublicAccountSpec) (plugin.FavoriteList, error)
}

func (b *fakeFavoriteBridge) FavoriteSources(_ context.Context) []plugin.FavoriteSourceEntry {
	return b.entries
}

func (b *fakeFavoriteBridge) FavoritePull(_ context.Context, sourceKey, cursor string) (plugin.FavoriteList, error) {
	return b.FavoritePullAccount(context.Background(), sourceKey, "", cursor)
}

func (b *fakeFavoriteBridge) FavoritePullAccount(_ context.Context, sourceKey, accountID, cursor string) (plugin.FavoriteList, error) {
	if b.pull == nil {
		return plugin.FavoriteList{}, service.ErrPluginCapabilityUnknown
	}
	return b.pull(context.Background(), sourceKey, accountID, cursor)
}

func (b *fakeFavoriteBridge) FavoriteRemove(_ context.Context, _ string, _ plugin.FavoriteRef) error {
	return nil
}

func (b *fakeFavoriteBridge) FavoriteScopes(_ context.Context, sourceKey, accountID string) (plugin.FavoriteScopeList, error) {
	if b.scopes == nil {
		return plugin.FavoriteScopeList{}, service.ErrPluginCapabilityUnknown
	}
	return b.scopes(context.Background(), sourceKey, accountID)
}

func (b *fakeFavoriteBridge) FavoriteScopePage(_ context.Context, sourceKey, accountID, scopeKey, cursor, meta string) (plugin.FavoriteScopePage, error) {
	if b.scopePage == nil {
		return plugin.FavoriteScopePage{}, service.ErrPluginCapabilityUnknown
	}
	return b.scopePage(context.Background(), sourceKey, accountID, scopeKey, cursor, meta)
}

func (b *fakeFavoriteBridge) FavoriteContent(_ context.Context, sourceKey, accountID, itemID, url string) (plugin.FavoriteContent, error) {
	if b.content == nil {
		return plugin.FavoriteContent{}, service.ErrPluginCapabilityUnknown
	}
	return b.content(context.Background(), sourceKey, accountID, itemID, url)
}

func (b *fakeFavoriteBridge) ParsePublicAccount(_ context.Context, sourceKey, input, label string) (plugin.FavoritePublicAccountSpec, error) {
	if b.parsePub == nil {
		return plugin.FavoritePublicAccountSpec{}, service.ErrPluginCapabilityUnknown
	}
	return b.parsePub(context.Background(), sourceKey, input, label)
}

func (b *fakeFavoriteBridge) RefreshPublicAccount(_ context.Context, sourceKey string, account plugin.FavoritePublicAccountSpec) (plugin.FavoritePublicAccountSpec, error) {
	if b.refreshPub == nil {
		return plugin.FavoritePublicAccountSpec{}, service.ErrPluginCapabilityUnknown
	}
	return b.refreshPub(context.Background(), sourceKey, account)
}

func (b *fakeFavoriteBridge) FetchPublicAccount(_ context.Context, sourceKey string, account plugin.FavoritePublicAccountSpec) (plugin.FavoriteList, error) {
	if b.fetchPub == nil {
		return plugin.FavoriteList{}, service.ErrPluginCapabilityUnknown
	}
	return b.fetchPub(context.Background(), sourceKey, account)
}

func (b *fakeFavoriteBridge) MCPTools(_ context.Context) []plugin.MCPToolEntry { return nil }
func (b *fakeFavoriteBridge) MCPCall(_ context.Context, _ string, _ map[string]any) (plugin.MCPToolResult, error) {
	return plugin.MCPToolResult{}, nil
}
func (b *fakeFavoriteBridge) SearchProviders(_ context.Context) []plugin.SearchProviderEntry {
	return nil
}
func (b *fakeFavoriteBridge) SearchQuery(_ context.Context, _ string) ([]plugin.SearchHit, error) {
	return nil, nil
}

func newFavoritePluginService(t *testing.T) (service.FavoriteService, repository.FavoriteRepository, repository.SettingsRepository) {
	t.Helper()
	db := testutil.NewTestDB(t)
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	creds := service.NewSiteCredentialService(settingsRepo)
	svc := service.NewFavoriteService(favRepo, settingsRepo, creds, nil)
	return svc, favRepo, settingsRepo
}

// 插件来源同步：条目投影带统计计数（Stats JSON），入库后可从仓储读回。
func TestFavoritePluginSource_SyncProjectStats(t *testing.T) {
	ctx := context.Background()
	svc, favRepo, _ := newFavoritePluginService(t)
	bridge := &fakeFavoriteBridge{
		entries: []plugin.FavoriteSourceEntry{{
			PluginID: "ghstars",
			Desc:     plugin.FavoriteSourceDescriptor{ID: "stars", Label: "GitHub 星标"},
		}},
		pull: func(_ context.Context, sourceKey, _, _ string) (plugin.FavoriteList, error) {
			return plugin.FavoriteList{Items: []plugin.FavoriteItem{{
				ID:     "repo-1",
				Title:  "krss",
				URL:    "https://github.com/kue02/krss",
				Author: "kue02",
				Stats:  &plugin.FavoriteStats{HasStars: true, Stars: 128, Language: "Go"},
			}}, Done: true}, nil
		},
	}
	service.SetPluginExtensionBridge(bridge)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	results, err := svc.Sync(ctx, "ghstars.stars")
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.Equal(t, 1, results[0].Added)

	list, _, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "ghstars.stars"})
	require.NoError(t, err)
	require.Len(t, list, 1)
	require.Equal(t, "repo-1", list[0].SourceItemID)
	require.Contains(t, list[0].Stats, "128")
	require.Contains(t, list[0].Stats, "Go")
}

// 插件公开主页：经桥接解析输入后落库，列表能读到账号。
func TestFavoritePluginSource_PublicAccountProxy(t *testing.T) {
	ctx := context.Background()
	svc, _, _ := newFavoritePluginService(t)
	bridge := &fakeFavoriteBridge{
		entries: []plugin.FavoriteSourceEntry{{
			PluginID: "xfavorites",
			Desc:     plugin.FavoriteSourceDescriptor{ID: "x", Label: "X", SupportsPublicAccounts: true},
		}},
		parsePub: func(_ context.Context, _, input, label string) (plugin.FavoritePublicAccountSpec, error) {
			return plugin.FavoritePublicAccountSpec{
				ID: "pub_x_alice", Source: "xfavorites.x", Input: input, Label: label,
				Name: "alice", Avatar: "https://example.com/a.png", UID: "alice",
				Routes: []string{"/x/user/alice"},
			}, nil
		},
	}
	service.SetPluginExtensionBridge(bridge)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	account, err := svc.AddPublicAccount(ctx, "xfavorites.x", "https://x.com/alice", "爱丽丝")
	require.NoError(t, err)
	require.Equal(t, "pub_x_alice", account.ID)
	require.Equal(t, "alice", account.Name)

	accounts, err := svc.ListPublicAccounts(ctx)
	require.NoError(t, err)
	require.Len(t, accounts, 1)
	require.Equal(t, "pub_x_alice", accounts[0].ID)
}

// 插件来源正文解析：桥接返回的正文 / 音频直接进详情结果。
func TestFavoritePluginSource_ContentDispatch(t *testing.T) {
	ctx := context.Background()
	svc, favRepo, _ := newFavoritePluginService(t)
	bridge := &fakeFavoriteBridge{
		entries: []plugin.FavoriteSourceEntry{{
			PluginID: "ghstars",
			Desc:     plugin.FavoriteSourceDescriptor{ID: "stars", Label: "GitHub 星标"},
		}},
		pull: func(_ context.Context, sourceKey, _, _ string) (plugin.FavoriteList, error) {
			return plugin.FavoriteList{Items: []plugin.FavoriteItem{{
				ID: "repo-1", Title: "krss", URL: "https://github.com/kue02/krss",
			}}, Done: true}, nil
		},
		content: func(_ context.Context, _, _, itemID, _ string) (plugin.FavoriteContent, error) {
			return plugin.FavoriteContent{Content: "<p>仓库 README</p>"}, nil
		},
	}
	service.SetPluginExtensionBridge(bridge)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	_, err := svc.Sync(ctx, "ghstars.stars")
	require.NoError(t, err)
	list, _, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "ghstars.stars"})
	require.NoError(t, err)
	require.Len(t, list, 1)

	content, err := svc.ResolveContent(ctx, list[0].ID)
	require.NoError(t, err)
	require.Equal(t, "<p>仓库 README</p>", content.Content)
}

// 凭证账号关联落库 + 第二轮按账号精确清理缺失项。
func TestFavoritePluginSource_AccountLinksAndPerAccountCleanup(t *testing.T) {
	ctx := context.Background()
	svc, favRepo, _ := newFavoritePluginService(t)
	var currentItems []string
	bridge := &fakeFavoriteBridge{
		entries: []plugin.FavoriteSourceEntry{{
			PluginID: "bilibilifavorites",
			Desc:     plugin.FavoriteSourceDescriptor{ID: "bilibili", Label: "B 站收藏", CredentialSite: "bilibili", Order: 10},
		}},
		pull: func(_ context.Context, _, _, _ string) (plugin.FavoriteList, error) {
			items := make([]plugin.FavoriteItem, 0, len(currentItems))
			for _, id := range currentItems {
				items = append(items, plugin.FavoriteItem{ID: id, Title: id, URL: "https://bilibili.com/" + id})
			}
			return plugin.FavoriteList{Items: items, Done: true}, nil
		},
	}
	service.SetPluginExtensionBridge(bridge)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	acc, err := svc.SaveSiteCookie(ctx, "bilibili", "Alice", "cookie-alice")
	require.NoError(t, err)

	currentItems = []string{"b1", "b2"}
	_, err = svc.Sync(ctx, "bilibilifavorites.bilibili")
	require.NoError(t, err)
	counts, err := favRepo.CountByAccount(ctx)
	require.NoError(t, err)
	require.Equal(t, int64(2), counts[acc.ID])

	// 第二轮只返回 b1：b2 应被按账号清理。
	currentItems = []string{"b1"}
	_, err = svc.Sync(ctx, "bilibilifavorites.bilibili")
	require.NoError(t, err)
	list, _, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibilifavorites.bilibili"})
	require.NoError(t, err)
	require.Len(t, list, 1)
	require.Equal(t, "b1", list[0].SourceItemID)
	counts, _ = favRepo.CountByAccount(ctx)
	require.Equal(t, int64(1), counts[acc.ID])
}

// 范围来源：范围列表落库 + 首面拉取 + 续拉派发 scope_page。
func TestFavoritePluginSource_ScopePersistAndLoadMore(t *testing.T) {
	ctx := context.Background()
	svc, favRepo, _ := newFavoritePluginService(t)
	scopePages := map[string]int{}
	bridge := &fakeFavoriteBridge{
		entries: []plugin.FavoriteSourceEntry{{
			PluginID: "zhihufavorites",
			Desc:     plugin.FavoriteSourceDescriptor{ID: "zhihu", Label: "知乎", SupportsScopes: true, Order: 20},
		}},
		scopes: func(_ context.Context, _, _ string) (plugin.FavoriteScopeList, error) {
			return plugin.FavoriteScopeList{Scopes: []plugin.FavoriteScopeDesc{
				{ScopeKey: "fav-1", Title: "收藏夹一", Total: 3, HasMore: true},
				{ScopeKey: "fav-2", Title: "收藏夹二", Total: 1},
			}}, nil
		},
		scopePage: func(_ context.Context, _, _, scopeKey, cursor, _ string) (plugin.FavoriteScopePage, error) {
			scopePages[scopeKey]++
			return plugin.FavoriteScopePage{
				Items:      []plugin.FavoriteItem{{ID: scopeKey + "-1", Title: scopeKey, URL: "https://zhihu.com/" + scopeKey}},
				HasMore:    scopeKey == "fav-1",
				NextCursor: "next-" + scopeKey,
				Total:      3,
			}, nil
		},
	}
	service.SetPluginExtensionBridge(bridge)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	_, err := svc.Sync(ctx, "zhihufavorites.zhihu")
	require.NoError(t, err)

	saved, err := favRepo.ListScopes(ctx, "zhihufavorites.zhihu", "")
	require.NoError(t, err)
	require.Len(t, saved, 2)
	require.Equal(t, 1, scopePages["fav-1"])
	require.Equal(t, 1, scopePages["fav-2"])

	var fav1 model.FavoriteScope
	for _, sc := range saved {
		if sc.ScopeKey == "fav-1" {
			fav1 = sc
		}
	}
	res, err := svc.LoadMoreScope(ctx, fav1.ID)
	require.NoError(t, err)
	require.Equal(t, 1, res.Added)
	require.Equal(t, 2, scopePages["fav-1"])
	savedAfter, err := favRepo.ListScopes(ctx, "zhihufavorites.zhihu", "")
	require.NoError(t, err)
	for _, sc := range savedAfter {
		if sc.ScopeKey == "fav-1" {
			require.Equal(t, "next-fav-1", sc.NextCursor)
			require.True(t, sc.HasMore)
		}
	}
}

// Truncated=true 时保留旧条目，不做缺失清理。
func TestFavoritePluginSource_TruncatedKeepsOld(t *testing.T) {
	ctx := context.Background()
	svc, favRepo, _ := newFavoritePluginService(t)
	require.NoError(t, favRepo.UpsertMany(ctx, []model.Favorite{{
		Source:       "xfavorites.x",
		SourceItemID: "old-1",
		Title:        "old",
		URL:          "https://x.com/old-1",
	}}))
	bridge := &fakeFavoriteBridge{
		entries: []plugin.FavoriteSourceEntry{{PluginID: "xfavorites", Desc: plugin.FavoriteSourceDescriptor{ID: "x", Label: "X", Order: 30}}},
		pull: func(_ context.Context, _, _, _ string) (plugin.FavoriteList, error) {
			return plugin.FavoriteList{
				Items:     []plugin.FavoriteItem{{ID: "new-1", Title: "new", URL: "https://x.com/new-1"}},
				Done:      true,
				Truncated: true,
			}, nil
		},
	}
	service.SetPluginExtensionBridge(bridge)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	results, err := svc.Sync(ctx, "xfavorites.x")
	require.NoError(t, err)
	require.True(t, results[0].Truncated)
	list, _, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "xfavorites.x"})
	require.NoError(t, err)
	require.Len(t, list, 2, "截断时旧条目保留")
}

// 拉取失败时保留旧条目，不做缺失清理。
func TestFavoritePluginSource_FailureKeepsOld(t *testing.T) {
	ctx := context.Background()
	svc, favRepo, _ := newFavoritePluginService(t)
	require.NoError(t, favRepo.UpsertMany(ctx, []model.Favorite{{
		Source:       "xfavorites.x",
		SourceItemID: "old-1",
		Title:        "old",
		URL:          "https://x.com/old-1",
	}}))
	pullCalls := 0
	bridge := &fakeFavoriteBridge{
		entries: []plugin.FavoriteSourceEntry{{PluginID: "xfavorites", Desc: plugin.FavoriteSourceDescriptor{ID: "x", Label: "X"}}},
		pull: func(_ context.Context, _, _, _ string) (plugin.FavoriteList, error) {
			pullCalls++
			return plugin.FavoriteList{}, errors.New("上游 500")
		},
	}
	service.SetPluginExtensionBridge(bridge)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	results, err := svc.Sync(ctx, "xfavorites.x")
	require.NoError(t, err)
	require.NotEmpty(t, results[0].Error)
	list, _, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "xfavorites.x"})
	require.NoError(t, err)
	require.Len(t, list, 1, "失败时旧条目保留")
}

// 风控结构化错误写冷却截止；冷却期内再次同步不再拉取。
func TestFavoritePluginSource_RiskControlCooldown(t *testing.T) {
	ctx := context.Background()
	svc, _, _ := newFavoritePluginService(t)
	pullCalls := 0
	bridge := &fakeFavoriteBridge{
		entries: []plugin.FavoriteSourceEntry{{PluginID: "ghstars", Desc: plugin.FavoriteSourceDescriptor{ID: "stars", Label: "GitHub 星标"}}},
		pull: func(_ context.Context, _, _, _ string) (plugin.FavoriteList, error) {
			pullCalls++
			return plugin.FavoriteList{}, plugin.NewFavoriteError(plugin.FavoriteErrorRiskControl, "风控拦截", 30)
		},
	}
	service.SetPluginExtensionBridge(bridge)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	first, err := svc.Sync(ctx, "ghstars.stars")
	require.NoError(t, err)
	require.NotEmpty(t, first[0].Error)
	require.Equal(t, 1, pullCalls)

	second, err := svc.Sync(ctx, "ghstars.stars")
	require.NoError(t, err)
	require.NotEmpty(t, second[0].Error)
	require.Equal(t, 1, pullCalls, "冷却期内不再拉取")
}

// 公开账号：单账号刷新资料（插件 Refresh）后再拉取条目。
func TestFavoritePluginSource_PublicAccountRefreshAndFetch(t *testing.T) {
	ctx := context.Background()
	svc, _, _ := newFavoritePluginService(t)
	refreshCalled, fetchCalled := 0, 0
	bridge := &fakeFavoriteBridge{
		entries: []plugin.FavoriteSourceEntry{{PluginID: "xfavorites", Desc: plugin.FavoriteSourceDescriptor{ID: "x", Label: "X", SupportsPublicAccounts: true}}},
		parsePub: func(_ context.Context, _, input, label string) (plugin.FavoritePublicAccountSpec, error) {
			return plugin.FavoritePublicAccountSpec{ID: "pub_x_alice", Source: "xfavorites.x", Input: input, Label: label, Name: "alice", Avatar: "a.png", UID: "alice"}, nil
		},
		refreshPub: func(_ context.Context, _ string, account plugin.FavoritePublicAccountSpec) (plugin.FavoritePublicAccountSpec, error) {
			refreshCalled++
			account.Name = "alice-2"
			return account, nil
		},
		fetchPub: func(_ context.Context, _ string, account plugin.FavoritePublicAccountSpec) (plugin.FavoriteList, error) {
			fetchCalled++
			return plugin.FavoriteList{Items: []plugin.FavoriteItem{{ID: "p1", Title: "post", URL: "https://x.com/p1"}}, Done: true}, nil
		},
	}
	service.SetPluginExtensionBridge(bridge)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	acc, err := svc.AddPublicAccount(ctx, "xfavorites.x", "https://x.com/alice", "爱丽丝")
	require.NoError(t, err)
	res, err := svc.SyncAccount(ctx, "xfavorites.x", acc.ID)
	require.NoError(t, err)
	require.Empty(t, res.Error)
	require.Equal(t, 1, refreshCalled)
	require.Equal(t, 1, fetchCalled)
}

// 来源按 descriptor.Order 排序，且状态带凭证/登录站点等前端契约字段。
func TestFavoritePluginSource_StatusOrderAndFields(t *testing.T) {
	ctx := context.Background()
	svc, _, _ := newFavoritePluginService(t)
	bridge := &fakeFavoriteBridge{
		entries: []plugin.FavoriteSourceEntry{
			{PluginID: "ghstars", Desc: plugin.FavoriteSourceDescriptor{ID: "stars", Label: "GitHub", Order: 40, CredentialSite: "gh", LoginSite: "gh",
				CredentialInputs: []plugin.FavoriteCredentialInput{{Field: "token", Label: "Token"}, {Field: "note", Label: "备注"}}}},
			{PluginID: "xfavorites", Desc: plugin.FavoriteSourceDescriptor{ID: "x", Label: "X", Order: 30, CredentialSite: "x", LoginSite: "x"}},
		},
	}
	service.SetPluginExtensionBridge(bridge)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	status, err := svc.Status(ctx)
	require.NoError(t, err)
	keys := make([]string, 0, 2)
	for _, st := range status {
		if strings.HasPrefix(st.Source, "ghstars.") || strings.HasPrefix(st.Source, "xfavorites.") {
			keys = append(keys, st.Source)
			require.NotEmpty(t, st.CredentialSite)
			require.NotEmpty(t, st.LoginSite)
		}
		if st.Source == "ghstars.stars" {
			require.Len(t, st.CredentialInputs, 2)
			require.Equal(t, "token", st.CredentialInputs[0].Field)
			require.Equal(t, "note", st.CredentialInputs[1].Field)
		}
	}
	require.Equal(t, []string{"xfavorites.x", "ghstars.stars"}, keys)
}

// 同一来源并发同步时 sourceSyncMutex 串行化：同一时刻只允许一路进入拉取。
func TestFavoritePluginSource_ConcurrencyMutex(t *testing.T) {
	ctx := context.Background()
	svc, _, _ := newFavoritePluginService(t)
	var mu sync.Mutex
	inFlight, maxInFlight := 0, 0
	bridge := &fakeFavoriteBridge{
		entries: []plugin.FavoriteSourceEntry{{PluginID: "xfavorites", Desc: plugin.FavoriteSourceDescriptor{ID: "x", Label: "X", Order: 30}}},
		pull: func(_ context.Context, _, _, _ string) (plugin.FavoriteList, error) {
			mu.Lock()
			inFlight++
			if inFlight > maxInFlight {
				maxInFlight = inFlight
			}
			mu.Unlock()
			time.Sleep(20 * time.Millisecond)
			mu.Lock()
			inFlight--
			mu.Unlock()
			return plugin.FavoriteList{Items: []plugin.FavoriteItem{{ID: "i1", Title: "t", URL: "https://x.com/i1"}}, Done: true}, nil
		},
	}
	service.SetPluginExtensionBridge(bridge)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	var wg sync.WaitGroup
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, _ = svc.Sync(ctx, "xfavorites.x")
		}()
	}
	wg.Wait()
	require.Equal(t, 1, maxInFlight, "同来源并发必须串行，不允许重入")
}

// 插件条目 savedAt：插件给值用插件值；缺失时已有保留原值，新条目按 now 递减兜底，绝不落零值；
// Stats 里的 platforms 一并入库并保留。
func TestFavoritePluginSource_SavedAtAndPlatforms(t *testing.T) {
	ctx := context.Background()
	svc, favRepo, _ := newFavoritePluginService(t)
	call := 0
	explicit, _ := time.Parse(time.RFC3339, "2025-01-02T03:04:05Z")
	bridge := &fakeFavoriteBridge{
		entries: []plugin.FavoriteSourceEntry{{
			PluginID: "githubstars",
			Desc:     plugin.FavoriteSourceDescriptor{ID: "stars", Label: "GitHub 星标"},
		}},
		pull: func(_ context.Context, _, _, _ string) (plugin.FavoriteList, error) {
			call++
			items := []plugin.FavoriteItem{
				{
					ID: "repo-new", Title: "new", URL: "https://github.com/a/new",
					Stats: &plugin.FavoriteStats{Language: "Go", Platforms: []string{"macos", "docker"}},
				},
				{ID: "repo-fallback", Title: "fallback", URL: "https://github.com/a/fallback"},
			}
			if call > 1 {
				items[1].SavedAt = explicit.Format(time.RFC3339)
			}
			return plugin.FavoriteList{Items: items, Done: true}, nil
		},
	}
	service.SetPluginExtensionBridge(bridge)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	results, err := svc.Sync(ctx, "githubstars.stars")
	require.NoError(t, err)
	require.Empty(t, results[0].Error)

	list, _, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "githubstars.stars"})
	require.NoError(t, err)
	require.Len(t, list, 2)
	first := map[string]model.Favorite{}
	for _, item := range list {
		first[item.SourceItemID] = item
	}
	require.False(t, first["repo-new"].SavedAt.IsZero())
	require.False(t, first["repo-fallback"].SavedAt.IsZero())
	require.Greater(t, first["repo-new"].SavedAt.Year(), 2000)
	require.True(t, first["repo-new"].SavedAt.After(first["repo-fallback"].SavedAt), "无 savedAt 的新条目应按 sync 时间递减排序")
	require.Contains(t, first["repo-new"].Stats, `"platforms":["macos","docker"]`)

	// 第二次同步：repo-new 无 savedAt → 保留原值；repo-fallback 给出显式 savedAt → 用插件值。
	results, err = svc.Sync(ctx, "githubstars.stars")
	require.NoError(t, err)
	require.Empty(t, results[0].Error)
	list, _, err = favRepo.List(ctx, repository.FavoriteListParams{Source: "githubstars.stars"})
	require.NoError(t, err)
	second := map[string]model.Favorite{}
	for _, item := range list {
		second[item.SourceItemID] = item
	}
	require.True(t, second["repo-new"].SavedAt.Equal(first["repo-new"].SavedAt), "已有 savedAt 应保留")
	require.True(t, second["repo-fallback"].SavedAt.Equal(explicit), "插件显式 savedAt 应生效")
}

// 插件声明条目内容形态：合法非 auto 值优先于宿主自动分类；非法 / auto / 空回退自动分类；
// KindSource 仍记 auto，用户手动标注后同步不覆盖。
func TestFavoritePluginSource_DeclaredKind(t *testing.T) {
	ctx := context.Background()
	svc, favRepo, _ := newFavoritePluginService(t)
	bridge := &fakeFavoriteBridge{
		entries: []plugin.FavoriteSourceEntry{{
			PluginID: "githubstars",
			Desc:     plugin.FavoriteSourceDescriptor{ID: "stars", Label: "GitHub 星标"},
		}},
		pull: func(_ context.Context, _, _, _ string) (plugin.FavoriteList, error) {
			return plugin.FavoriteList{Items: []plugin.FavoriteItem{
				{ID: "repo-article", Title: "kue02/krss", URL: "https://github.com/kue02/krss", Kind: model.FavoriteKindArticle},
				{ID: "repo-upper", Title: "a/b", URL: "https://github.com/a/b", Kind: " Article "},
				{ID: "repo-invalid", Title: "c/d", URL: "https://github.com/c/d", Kind: "bogus"},
				{ID: "repo-auto", Title: "e/f", URL: "https://github.com/e/f", Kind: "auto"},
				{ID: "repo-empty", Title: "g/h", URL: "https://github.com/g/h"},
			}, Done: true}, nil
		},
	}
	service.SetPluginExtensionBridge(bridge)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	results, err := svc.Sync(ctx, "githubstars.stars")
	require.NoError(t, err)
	require.Empty(t, results[0].Error)

	load := func() map[string]model.Favorite {
		list, _, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "githubstars.stars"})
		require.NoError(t, err)
		out := map[string]model.Favorite{}
		for _, item := range list {
			out[item.SourceItemID] = item
		}
		return out
	}
	first := load()
	require.Equal(t, model.FavoriteKindArticle, first["repo-article"].Kind)
	require.Equal(t, model.FavoriteKindSourceAuto, first["repo-article"].KindSource)
	require.Equal(t, model.FavoriteKindArticle, first["repo-upper"].Kind, "声明值应忽略大小写与空白")
	for _, id := range []string{"repo-invalid", "repo-auto", "repo-empty"} {
		require.Equal(t, model.FavoriteKindOther, first[id].Kind, "%s 应回退自动分类（github 仓库自动结果为 other）", id)
		require.Equal(t, model.FavoriteKindSourceAuto, first[id].KindSource)
	}

	// 用户手动标注 video 后，即使插件同步声明 article 也不被覆盖。
	_, err = svc.SetKind(ctx, first["repo-article"].ID, model.FavoriteKindVideo)
	require.NoError(t, err)
	results, err = svc.Sync(ctx, "githubstars.stars")
	require.NoError(t, err)
	require.Empty(t, results[0].Error)
	second := load()
	require.Equal(t, model.FavoriteKindVideo, second["repo-article"].Kind)
	require.Equal(t, model.FavoriteKindSourceManual, second["repo-article"].KindSource)
}
