package service_test

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

// 扩展点宿主桥接：收藏来源 / MCP 工具 / 搜索来源 / 主题库。
// 这里用一个 fake 插件同时实现三个可选接口，验证注册 / 停用消失 / 权限门禁 / 调用 / 失败隔离。

type extProbePlugin struct {
	fakePluginWithAction

	favorites []plugin.FavoriteSourceDescriptor
	mcpTools  []plugin.MCPToolDescriptor
	searchers []plugin.SearchProviderInfo

	pullCalls   int
	removeCalls int
	// 最近一次调用插件时收到的来源 ID（应等于描述符 ID，不含宿主合成前缀）。
	lastPullSourceID   string
	lastRemoveSourceID string
	lastRemoveRef      plugin.FavoriteRef
	mcpCalls           int
	searchCalls        int

	failSearch bool
	failMCP    bool
	removeErr  error
}

func (p *extProbePlugin) FavoriteSources() []plugin.FavoriteSourceDescriptor { return p.favorites }
func (p *extProbePlugin) PullFavorites(_ context.Context, req plugin.FavoritePullRequest) (plugin.FavoriteList, error) {
	p.pullCalls++
	p.lastPullSourceID = req.SourceID
	return plugin.FavoriteList{
		Items: []plugin.FavoriteItem{{ID: "fav-1", Title: "标题", URL: "https://example.com/1"}},
		Done:  true,
	}, nil
}
func (p *extProbePlugin) RemoveFavorite(_ context.Context, sourceID string, ref plugin.FavoriteRef) error {
	p.removeCalls++
	p.lastRemoveSourceID = sourceID
	p.lastRemoveRef = ref
	return p.removeErr
}

func (p *extProbePlugin) MCPTools() []plugin.MCPToolDescriptor { return p.mcpTools }
func (p *extProbePlugin) CallMCPTool(_ context.Context, toolID string, args map[string]any) (plugin.MCPToolResult, error) {
	p.mcpCalls++
	if p.failMCP {
		return plugin.MCPToolResult{}, errProbeBoom
	}
	return plugin.MCPToolResult{Content: []any{map[string]any{"tool": toolID, "args": args}}}, nil
}

func (p *extProbePlugin) SearchProviders() []plugin.SearchProviderInfo { return p.searchers }
func (p *extProbePlugin) Search(_ context.Context, query string) ([]plugin.SearchHit, error) {
	p.searchCalls++
	if p.failSearch {
		return nil, errProbeBoom
	}
	return []plugin.SearchHit{{ID: "h1", Title: query, URL: "https://example.com/h1"}}, nil
}

var errProbeBoom = errProbe("boom")

type errProbe string

func (e errProbe) Error() string { return string(e) }

const extPluginID = "ext-probe"

type extService interface {
	FavoriteSources(ctx context.Context) []plugin.FavoriteSourceEntry
	FavoritePull(ctx context.Context, sourceKey, cursor string) (plugin.FavoriteList, error)
	FavoritePullAccount(ctx context.Context, sourceKey, accountID, cursor string) (plugin.FavoriteList, error)
	FavoriteRemove(ctx context.Context, sourceKey string, ref plugin.FavoriteRef) error
	FavoriteScopes(ctx context.Context, sourceKey, accountID string) (plugin.FavoriteScopeList, error)
	FavoriteScopePage(ctx context.Context, sourceKey, accountID, scopeKey, cursor, meta string) (plugin.FavoriteScopePage, error)
	FavoriteContent(ctx context.Context, sourceKey, accountID, itemID, url string) (plugin.FavoriteContent, error)
	ParsePublicAccount(ctx context.Context, sourceKey, input, label string) (plugin.FavoritePublicAccountSpec, error)
	RefreshPublicAccount(ctx context.Context, sourceKey string, account plugin.FavoritePublicAccountSpec) (plugin.FavoritePublicAccountSpec, error)
	FetchPublicAccount(ctx context.Context, sourceKey string, account plugin.FavoritePublicAccountSpec) (plugin.FavoriteList, error)
	MCPTools(ctx context.Context) []plugin.MCPToolEntry
	MCPCall(ctx context.Context, qualified string, args map[string]any) (plugin.MCPToolResult, error)
	SearchProviders(ctx context.Context) []plugin.SearchProviderEntry
	SearchQuery(ctx context.Context, query string) ([]plugin.SearchHit, error)
	PluginHostThemes(ctx context.Context, pluginID string) ([]plugin.HostTheme, error)
	PluginHostTheme(ctx context.Context, pluginID, themeID string) (plugin.HostThemeDetail, error)
	PluginHostDeleteTheme(ctx context.Context, pluginID, themeID string) error
}

type extFixture struct {
	svc      extService
	grants   repository.PluginGrantRepository
	reg      *plugin.Registry
	settings *settingsStub
	probe    *extProbePlugin
}

func newExtFixture(t *testing.T, declared, granted []string, probe *extProbePlugin) *extFixture {
	t.Helper()
	db := testutil.NewTestDB(t)
	grants := repository.NewPluginGrantRepository(db)
	reg := plugin.NewRegistry()

	if probe == nil {
		probe = &extProbePlugin{
			favorites: []plugin.FavoriteSourceDescriptor{{ID: "self", Label: "探针收藏"}},
			mcpTools:  []plugin.MCPToolDescriptor{{ID: "tool-a", Label: "探针工具"}},
			searchers: []plugin.SearchProviderInfo{{ID: "web", Label: "探针搜索"}},
		}
	}
	probe.meta = plugin.Meta{ID: extPluginID, Permissions: declared}
	probe.action = fakeAction{id: "noop"}
	require.NoError(t, reg.Register(probe))

	settings := newSettingsStub()
	svc := service.NewPluginService(reg, newFakePluginRepo(), settings,
		service.WithPluginGrantRepo(grants),
	)
	ext, ok := svc.(extService)
	require.True(t, ok, "PluginService 应实现扩展桥接接口")

	f := &extFixture{svc: ext, grants: grants, reg: reg, settings: settings, probe: probe}
	if len(granted) > 0 {
		grantTestPermissions(t, grants, extPluginID, granted...)
	}
	return f
}

func TestExt_FavoriteSources_GatingAndLifecycle(t *testing.T) {
	ctx := context.Background()
	f := newExtFixture(t, []string{plugin.PermissionFavoritesSync, plugin.PermissionFavoritesWrite}, nil, nil)

	// 未授权：枚举为空。
	require.Empty(t, f.svc.FavoriteSources(ctx))

	// 只授予 favorites.sync：来源出现，可拉取；取消收藏仍被拒（favorites.write 未授权）。
	grantTestPermissions(t, f.grants, extPluginID, plugin.PermissionFavoritesSync)
	require.Len(t, f.svc.FavoriteSources(ctx), 1)

	list, err := f.svc.FavoritePull(ctx, extPluginID+".self", "")
	require.NoError(t, err)
	require.Len(t, list.Items, 1)
	require.Equal(t, "self", f.probe.lastPullSourceID, "插件收到的是描述符 ID，不是宿主合成的带前缀 key")

	err = f.svc.FavoriteRemove(ctx, extPluginID+".self", plugin.FavoriteRef{ItemID: "fav-1"})
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)

	// 授予 favorites.write：取消收藏放行。
	grantTestPermissions(t, f.grants, extPluginID, plugin.PermissionFavoritesWrite)
	err = f.svc.FavoriteRemove(ctx, extPluginID+".self", plugin.FavoriteRef{ItemID: "fav-1"})
	require.NoError(t, err)
	require.Equal(t, "self", f.probe.lastRemoveSourceID, "取消收藏传给插件的 sourceID 是描述符 ID")
	require.Equal(t, "self", f.probe.lastRemoveRef.SourceID, "ref.SourceID 是描述符 ID")
	require.Equal(t, "fav-1", f.probe.lastRemoveRef.ItemID)

	// 停用插件：来源从枚举消失（停用即消失，零残留）。
	f.reg.SetEnabled(extPluginID, false)
	require.Empty(t, f.svc.FavoriteSources(ctx))
}

func TestExt_MCPTools_RegisterAndRoute(t *testing.T) {
	ctx := context.Background()
	f := newExtFixture(t, []string{plugin.PermissionMCPTool}, nil, nil)

	require.Empty(t, f.svc.MCPTools(ctx))

	grantTestPermissions(t, f.grants, extPluginID, plugin.PermissionMCPTool)
	tools := f.svc.MCPTools(ctx)
	require.Len(t, tools, 1)
	require.Equal(t, extPluginID+".tool-a", tools[0].PluginID+"."+tools[0].Desc.ID)

	// 路由到插件工具。
	res, err := f.svc.MCPCall(ctx, extPluginID+".tool-a", map[string]any{"q": 1})
	require.NoError(t, err)
	require.Len(t, res.Content, 1)

	// 未知工具名 ⇒ 未注册错误（交由内置链路兜底）。
	_, err = f.svc.MCPCall(ctx, extPluginID+".nope", nil)
	require.ErrorIs(t, err, service.ErrPluginCapabilityUnknown)
}

func TestExt_Search_IsolationAndCoexistence(t *testing.T) {
	ctx := context.Background()

	// 一个失败探针 + 一个正常探针：失败的只跳过，不影响正常结果。
	bad := &extProbePlugin{searchers: []plugin.SearchProviderInfo{{ID: "bad", Label: "坏源"}}, failSearch: true}
	bad.meta = plugin.Meta{ID: "ext-bad", Permissions: []string{plugin.PermissionSearchProvider}}
	bad.action = fakeAction{id: "noop"}

	db := testutil.NewTestDB(t)
	grants := repository.NewPluginGrantRepository(db)
	reg := plugin.NewRegistry()
	good := &extProbePlugin{searchers: []plugin.SearchProviderInfo{{ID: "good", Label: "好源"}}}
	good.meta = plugin.Meta{ID: extPluginID, Permissions: []string{plugin.PermissionSearchProvider}}
	good.action = fakeAction{id: "noop"}
	require.NoError(t, reg.Register(good))
	require.NoError(t, reg.Register(bad))
	grantTestPermissions(t, grants, extPluginID, plugin.PermissionSearchProvider)
	grantTestPermissions(t, grants, "ext-bad", plugin.PermissionSearchProvider)

	svc := service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub(),
		service.WithPluginGrantRepo(grants),
	)
	ext := svc.(extService)

	hits, err := ext.SearchQuery(ctx, "hello")
	require.NoError(t, err)
	require.Len(t, hits, 1)
	require.Equal(t, "好源", hits[0].SourceLabel)
	require.Equal(t, 1, good.searchCalls)
	require.Equal(t, 1, bad.searchCalls)
}

func TestExt_ThemeHost_ReadDeleteGuard(t *testing.T) {
	ctx := context.Background()
	f := newExtFixture(t, []string{plugin.PermissionThemeRead, plugin.PermissionThemeWrite},
		[]string{plugin.PermissionThemeRead, plugin.PermissionThemeWrite}, nil)

	// 预置一条导入主题。
	blob := map[string]any{
		"themes": []map[string]any{
			{"id": "vsc-acme-dark", "name": "Acme Dark", "mode": "dark", "source": "vscode", "tokens": map[string]string{}, "importedAt": time.Now().UnixMilli()},
		},
	}
	raw, _ := json.Marshal(blob)
	f.settings.data["ui.theme_library"] = model.Setting{Key: "ui.theme_library", Value: string(raw)}

	// 列表 + 读取。
	themes, err := f.svc.PluginHostThemes(ctx, extPluginID)
	require.NoError(t, err)
	require.Len(t, themes, 1)
	require.Equal(t, "vsc-acme-dark", themes[0].ID)

	detail, err := f.svc.PluginHostTheme(ctx, extPluginID, "vsc-acme-dark")
	require.NoError(t, err)
	require.Equal(t, "Acme Dark", detail.Name)
	require.NotNil(t, detail.Detail)

	// 内置主题删除保护。
	err = f.svc.PluginHostDeleteTheme(ctx, extPluginID, "dark")
	require.ErrorIs(t, err, service.ErrPluginThemeBuiltinProtected)

	// 不存在 ⇒ 404 语义。
	_, err = f.svc.PluginHostTheme(ctx, extPluginID, "nope")
	require.ErrorIs(t, err, service.ErrNotFound)

	// 删除成功后库里为空。
	require.NoError(t, f.svc.PluginHostDeleteTheme(ctx, extPluginID, "vsc-acme-dark"))
	themes, err = f.svc.PluginHostThemes(ctx, extPluginID)
	require.NoError(t, err)
	require.Empty(t, themes)
}

func TestExt_OutboundMCP_MergesPluginTools(t *testing.T) {
	ctx := context.Background()
	f := newExtFixture(t, []string{plugin.PermissionMCPTool}, nil, nil)
	grantTestPermissions(t, f.grants, extPluginID, plugin.PermissionMCPTool)
	service.SetPluginExtensionBridge(f.svc)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	conn := testutil.NewTestDB(t)
	settingsRepo := repository.NewSettingsRepository(conn)
	feedRepo := repository.NewFeedRepository(conn)
	folderRepo := repository.NewFolderRepository(conn)
	entryRepo := repository.NewEntryRepository(conn)
	entryService := service.NewEntryService(entryRepo, feedRepo, folderRepo, nil)
	outbound := service.NewMCPOutboundService(settingsRepo, entryService, feedRepo, folderRepo)

	names := make([]string, 0)
	for _, tool := range outbound.Tools(ctx) {
		names = append(names, tool.Name)
	}
	require.Contains(t, names, extPluginID+".tool-a")

	res, err := outbound.CallTool(ctx, extPluginID+".tool-a", map[string]any{"x": 2})
	require.NoError(t, err)
	require.NotEmpty(t, res.Content)
}

// 插件来源收藏在收藏服务链路里的同步 / 列表筛选 / 计数 / 取消：经桥接入库，再走既有仓储链路。
func TestExt_FavoriteServiceChain_SyncListCountRemove(t *testing.T) {
	ctx := context.Background()
	f := newExtFixture(t,
		[]string{plugin.PermissionFavoritesSync, plugin.PermissionFavoritesWrite},
		[]string{plugin.PermissionFavoritesSync, plugin.PermissionFavoritesWrite}, nil)
	service.SetPluginExtensionBridge(f.svc)
	t.Cleanup(func() { service.SetPluginExtensionBridge(nil) })

	db := testutil.NewTestDB(t)
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	creds := service.NewSiteCredentialService(settingsRepo)
	favService := service.NewFavoriteService(favRepo, settingsRepo, creds, nil)

	sourceKey := extPluginID + ".self"

	// 同步插件来源：拉取 1 条入库。
	results, err := favService.Sync(ctx, sourceKey)
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.Equal(t, 1, results[0].Added)

	// 列表按来源筛选 + 计数。
	list, err := favService.List(ctx, repository.FavoriteListParams{Source: sourceKey})
	require.NoError(t, err)
	require.Equal(t, int64(1), list.Total)
	require.Equal(t, int64(1), list.Counts[sourceKey])

	// 状态列表含插件来源，名称来自描述符。
	statuses, err := favService.Status(ctx)
	require.NoError(t, err)
	var found bool
	for _, st := range statuses {
		if st.Source == sourceKey {
			found = true
			require.Equal(t, "探针收藏", st.Name)
			require.Equal(t, extPluginID, st.PluginID, "后端直接下发 pluginId，前端不靠拆 source 猜")
			require.Equal(t, "self", st.SourceID)
		}
	}
	require.True(t, found)

	// 取消收藏：桥接被调，本地记录删除。
	require.NotEmpty(t, list.Items)
	require.NoError(t, favService.Remove(ctx, list.Items[0].ID))
	require.Equal(t, 1, f.probe.removeCalls)

	list, err = favService.List(ctx, repository.FavoriteListParams{Source: sourceKey})
	require.NoError(t, err)
	require.Equal(t, int64(0), list.Total)
}
