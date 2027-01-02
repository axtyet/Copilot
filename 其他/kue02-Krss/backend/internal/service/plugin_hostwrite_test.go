package service_test

import (
	"context"
	"testing"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	repomock "krss/backend/internal/repository/mock"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
	servicemock "krss/backend/internal/service/mock"
)

type hostWriteService interface {
	PluginHostEntrySetRead(ctx context.Context, pluginID, entryID string, read bool) error
	PluginHostEntrySetStarred(ctx context.Context, pluginID, entryID string, starred bool) error
	PluginHostCreateFeed(ctx context.Context, pluginID string, in plugin.HostFeedInput) (plugin.HostFeed, error)
	PluginHostUpdateFeed(ctx context.Context, pluginID, id string, in plugin.HostFeedUpdate) error
	PluginHostMoveFeed(ctx context.Context, pluginID, id, folderID string) error
	PluginHostDeleteFeed(ctx context.Context, pluginID, id string) error
	PluginHostCreateFolder(ctx context.Context, pluginID string, in plugin.HostFolderInput) (plugin.HostFolder, error)
	PluginHostUpdateFolder(ctx context.Context, pluginID, id string, in plugin.HostFolderUpdate) error
	PluginHostMoveFolder(ctx context.Context, pluginID, id, parentID string) error
	PluginHostDeleteFolder(ctx context.Context, pluginID, id string) error
	PluginHostCreateFilter(ctx context.Context, pluginID string, in plugin.HostFilterInput) (plugin.HostFilter, error)
	PluginHostUpdateFilter(ctx context.Context, pluginID, id string, in plugin.HostFilterInput) error
	PluginHostToggleFilter(ctx context.Context, pluginID, id string, enabled bool) error
	PluginHostDeleteFilter(ctx context.Context, pluginID, id string, revert bool) error
	PluginHostCredentials(ctx context.Context, pluginID, site string) (map[string]string, error)
	PluginHostSaveCredentials(ctx context.Context, pluginID, site string, values map[string]string) error
	PluginHostRSSHub(ctx context.Context, pluginID string) (plugin.RSSHubConfig, error)
	PluginHostRecordImpressions(ctx context.Context, pluginID string, entryIDs []string) (int, error)
	PluginHostRecordDwell(ctx context.Context, pluginID, entryID string, dwellMs int64) error
}

type hostWriteFixture struct {
	svc        hostWriteService
	entries    *servicemock.MockEntryService
	feeds      *servicemock.MockFeedService
	folders    *servicemock.MockFolderService
	folderRepo *repomock.MockFolderRepository
	filters    *servicemock.MockFilterService
	grants     repository.PluginGrantRepository
	reg        *plugin.Registry
	settings   *settingsStub
}

const hostWritePluginID = "host-write-probe"

func newHostWriteFixture(t *testing.T, declared, granted []string, creds service.SiteCredentialService) *hostWriteFixture {
	t.Helper()
	ctrl := gomock.NewController(t)
	db := testutil.NewTestDB(t)
	grants := repository.NewPluginGrantRepository(db)
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(fakePluginWithAction{
		action: fakeAction{id: "noop"},
		meta: plugin.Meta{
			ID:              hostWritePluginID,
			Permissions:     declared,
			CredentialSites: []string{"bilibili"},
		},
	}))
	if len(granted) > 0 {
		grantTestPermissions(t, grants, hostWritePluginID, granted...)
	}
	entries := servicemock.NewMockEntryService(ctrl)
	feeds := servicemock.NewMockFeedService(ctrl)
	folders := servicemock.NewMockFolderService(ctrl)
	folderRepo := repomock.NewMockFolderRepository(ctrl)
	filters := servicemock.NewMockFilterService(ctrl)
	opts := []service.PluginServiceOption{
		service.WithPluginGrantRepo(grants),
		service.WithPluginHostWrite(service.PluginHostWriteDeps{
			Entries: entries, Feeds: feeds, Folders: folders, FolderRepo: folderRepo, Filters: filters,
		}),
	}
	if creds != nil {
		opts = append(opts, service.WithSiteCredentials(creds))
	}
	stub := newSettingsStub()
	svc := service.NewPluginService(reg, newFakePluginRepo(), stub, opts...)
	hw, ok := svc.(hostWriteService)
	require.True(t, ok, "PluginService 应实现宿主写接口")
	return &hostWriteFixture{
		svc: hw, entries: entries, feeds: feeds, folders: folders, folderRepo: folderRepo,
		filters: filters, grants: grants, reg: reg, settings: stub,
	}
}

func TestPluginHostWrite_PermissionGates(t *testing.T) {
	ctx := context.Background()
	// 声明了全部写权限但尚未授权：全部 403。
	f := newHostWriteFixture(t,
		[]string{plugin.PermissionEntriesWrite, plugin.PermissionFeedsWrite, plugin.PermissionFoldersWrite, plugin.PermissionFiltersWrite, plugin.PermissionCredentials},
		nil, nil)

	_, err := f.svc.PluginHostCreateFeed(ctx, hostWritePluginID, plugin.HostFeedInput{URL: "https://x.example/rss"})
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	_, err = f.svc.PluginHostCreateFolder(ctx, hostWritePluginID, plugin.HostFolderInput{Name: "A"})
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	_, err = f.svc.PluginHostCreateFilter(ctx, hostWritePluginID, plugin.HostFilterInput{Name: "R"})
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	err = f.svc.PluginHostEntrySetRead(ctx, hostWritePluginID, "1", true)
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	_, err = f.svc.PluginHostRecordImpressions(ctx, hostWritePluginID, []string{"1"})
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	err = f.svc.PluginHostRecordDwell(ctx, hostWritePluginID, "1", 3000)
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)

	// 未知插件。
	_, err = f.svc.PluginHostCreateFeed(ctx, "ghost", plugin.HostFeedInput{URL: "https://x.example/rss"})
	require.ErrorIs(t, err, service.ErrPluginNotFound)

	// 只授予 entries:write：条目写放行，其余写仍 403。
	grantTestPermissions(t, f.grants, hostWritePluginID, plugin.PermissionEntriesWrite)
	f.entries.EXPECT().MarkAsRead(gomock.Any(), int64(7), true).Return(nil)
	require.NoError(t, f.svc.PluginHostEntrySetRead(ctx, hostWritePluginID, "7", true))
	_, err = f.svc.PluginHostCreateFeed(ctx, hostWritePluginID, plugin.HostFeedInput{URL: "https://x.example/rss"})
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)

	// 停用后拒绝。
	require.True(t, f.reg.SetEnabled(hostWritePluginID, false))
	err = f.svc.PluginHostEntrySetRead(ctx, hostWritePluginID, "7", true)
	require.ErrorIs(t, err, service.ErrPluginDisabled)
	_, err = f.svc.PluginHostRecordImpressions(ctx, hostWritePluginID, []string{"7"})
	require.ErrorIs(t, err, service.ErrPluginDisabled)
	err = f.svc.PluginHostRecordDwell(ctx, hostWritePluginID, "7", 3000)
	require.ErrorIs(t, err, service.ErrPluginDisabled)
}

func TestPluginHostWrite_EntryAndFeed(t *testing.T) {
	ctx := context.Background()
	f := newHostWriteFixture(t,
		[]string{plugin.PermissionEntriesWrite, plugin.PermissionFeedsWrite},
		[]string{plugin.PermissionEntriesWrite, plugin.PermissionFeedsWrite}, nil)

	// 条目已读 / 星标。
	f.entries.EXPECT().MarkAsRead(gomock.Any(), int64(7), false).Return(nil)
	require.NoError(t, f.svc.PluginHostEntrySetRead(ctx, hostWritePluginID, "7", false))
	f.entries.EXPECT().MarkAsStarred(gomock.Any(), int64(8), true).Return(nil)
	require.NoError(t, f.svc.PluginHostEntrySetStarred(ctx, hostWritePluginID, "8", true))

	// 非法 id。
	require.ErrorIs(t, f.svc.PluginHostEntrySetRead(ctx, hostWritePluginID, "abc", true), service.ErrInvalid)

	// 新建订阅。
	f.feeds.EXPECT().Add(gomock.Any(), "https://x.example/rss", (*int64)(nil), "我的订阅", "article").
		Return(model.Feed{ID: 101, Title: "我的订阅", URL: "https://x.example/rss", Type: "article"}, nil)
	feed, err := f.svc.PluginHostCreateFeed(ctx, hostWritePluginID, plugin.HostFeedInput{URL: "https://x.example/rss", Title: "我的订阅", FeedType: "article"})
	require.NoError(t, err)
	require.Equal(t, "101", feed.ID)

	// 修改订阅。
	title := "改名"
	f.feeds.EXPECT().UpdateFeed(gomock.Any(), gomock.Any()).Return(model.Feed{ID: 101, Title: "改名"}, nil)
	require.NoError(t, f.svc.PluginHostUpdateFeed(ctx, hostWritePluginID, "101", plugin.HostFeedUpdate{Title: &title}))

	// 移动订阅到文件夹 11。
	f.feeds.EXPECT().MoveToFolder(gomock.Any(), int64(101), gomock.Any()).Return(model.Feed{ID: 101}, nil)
	require.NoError(t, f.svc.PluginHostMoveFeed(ctx, hostWritePluginID, "101", "11"))

	// 删除订阅。
	f.feeds.EXPECT().Delete(gomock.Any(), int64(101)).Return(nil)
	require.NoError(t, f.svc.PluginHostDeleteFeed(ctx, hostWritePluginID, "101"))
}

func TestPluginHostWrite_FolderAndFilter(t *testing.T) {
	ctx := context.Background()
	f := newHostWriteFixture(t,
		[]string{plugin.PermissionFoldersWrite, plugin.PermissionFiltersWrite},
		[]string{plugin.PermissionFoldersWrite, plugin.PermissionFiltersWrite}, nil)

	// 新建文件夹。
	f.folders.EXPECT().Create(gomock.Any(), "Tech", (*int64)(nil), "").Return(model.Folder{ID: 21, Name: "Tech"}, nil)
	folder, err := f.svc.PluginHostCreateFolder(ctx, hostWritePluginID, plugin.HostFolderInput{Name: "Tech"})
	require.NoError(t, err)
	require.Equal(t, "21", folder.ID)

	// 重命名 + 移动：先取当前名（FolderRepo），再 Update。
	f.folderRepo.EXPECT().GetByID(gomock.Any(), int64(21)).Return(model.Folder{ID: 21, Name: "Tech"}, nil)
	f.folders.EXPECT().Update(gomock.Any(), int64(21), "Tech", gomock.Any(), (*int64)(nil)).Return(model.Folder{ID: 21, Name: "Tech"}, nil)
	require.NoError(t, f.svc.PluginHostMoveFolder(ctx, hostWritePluginID, "21", "5"))

	// 删除文件夹。
	f.folders.EXPECT().Delete(gomock.Any(), int64(21)).Return(nil)
	require.NoError(t, f.svc.PluginHostDeleteFolder(ctx, hostWritePluginID, "21"))

	// 新建规则。
	f.filters.EXPECT().Create(gomock.Any(), gomock.Any()).Return(model.Filter{ID: 31, Name: "R", Kind: model.FilterKindRule, Enabled: true}, nil)
	filter, err := f.svc.PluginHostCreateFilter(ctx, hostWritePluginID, plugin.HostFilterInput{Name: "R"})
	require.NoError(t, err)
	require.Equal(t, "31", filter.ID)

	// 修改规则。
	f.filters.EXPECT().Update(gomock.Any(), int64(31), gomock.Any()).Return(model.Filter{ID: 31, Name: "R"}, nil)
	require.NoError(t, f.svc.PluginHostUpdateFilter(ctx, hostWritePluginID, "31", plugin.HostFilterInput{Name: "R"}))

	// 启停。
	f.filters.EXPECT().Update(gomock.Any(), int64(31), gomock.Any()).Return(model.Filter{ID: 31, Enabled: false}, nil)
	require.NoError(t, f.svc.PluginHostToggleFilter(ctx, hostWritePluginID, "31", false))

	// 删除规则（不撤销）。
	f.filters.EXPECT().Delete(gomock.Any(), int64(31), false).Return(int64(0), nil)
	require.NoError(t, f.svc.PluginHostDeleteFilter(ctx, hostWritePluginID, "31", false))
}

func TestPluginHostCredentials_RoundTrip(t *testing.T) {
	ctx := context.Background()
	db := testutil.NewTestDB(t)
	settingsRepo := repository.NewSettingsRepository(db)
	creds := service.NewSiteCredentialService(settingsRepo)

	f := newHostWriteFixture(t,
		[]string{plugin.PermissionCredentials},
		[]string{plugin.PermissionCredentials}, creds)

	// 写入并读回。
	require.NoError(t, f.svc.PluginHostSaveCredentials(ctx, hostWritePluginID, "bilibili", map[string]string{"token": "abc", "apiKey": "k-1"}))
	got, err := f.svc.PluginHostCredentials(ctx, hostWritePluginID, "bilibili")
	require.NoError(t, err)
	require.Equal(t, map[string]string{"token": "abc", "apiKey": "k-1"}, got)

	// 未声明站点拒绝。
	_, err = f.svc.PluginHostCredentials(ctx, hostWritePluginID, "zhihu")
	require.ErrorIs(t, err, service.ErrPluginCredentialSiteUndeclared)
	err = f.svc.PluginHostSaveCredentials(ctx, hostWritePluginID, "zhihu", map[string]string{"cookie": "x"})
	require.ErrorIs(t, err, service.ErrPluginCredentialSiteUndeclared)
}

func TestPluginHostRSSHub(t *testing.T) {
	ctx := context.Background()
	// 未授权：门禁失败。
	gate := newHostWriteFixture(t, []string{plugin.PermissionCredentials}, nil, nil)
	_, err := gate.svc.PluginHostRSSHub(ctx, hostWritePluginID)
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)

	// 已授权：未配置时默认 https://rsshub.app，accessKey 为空。
	f := newHostWriteFixture(t, []string{plugin.PermissionCredentials}, []string{plugin.PermissionCredentials}, nil)
	cfg, err := f.svc.PluginHostRSSHub(ctx, hostWritePluginID)
	require.NoError(t, err)
	require.Equal(t, "https://rsshub.app", cfg.BaseURL)
	require.Empty(t, cfg.AccessKey)

	// 已写入插件键：读回 base_url / access_key。
	require.NoError(t, f.settings.Set(ctx, "plugin.rsshub.base_url", "https://rsshub.example.com"))
	require.NoError(t, f.settings.Set(ctx, "plugin.rsshub.access_key", "secret-123"))
	cfg, err = f.svc.PluginHostRSSHub(ctx, hostWritePluginID)
	require.NoError(t, err)
	require.Equal(t, "https://rsshub.example.com", cfg.BaseURL)
	require.Equal(t, "secret-123", cfg.AccessKey)
}

func TestPluginHostCredentials_NotGranted(t *testing.T) {
	ctx := context.Background()
	db := testutil.NewTestDB(t)
	settingsRepo := repository.NewSettingsRepository(db)
	creds := service.NewSiteCredentialService(settingsRepo)
	// 声明了 credentials 但未授权。
	f := newHostWriteFixture(t, []string{plugin.PermissionCredentials}, nil, creds)
	_, err := f.svc.PluginHostCredentials(ctx, hostWritePluginID, "bilibili")
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
}
