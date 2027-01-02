package service_test

import (
	"context"
	"errors"
	"strconv"
	"strings"
	"testing"
	"time"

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

type hostDataService interface {
	PluginHostFeeds(ctx context.Context, pluginID string) ([]plugin.HostFeed, error)
	PluginHostFolders(ctx context.Context, pluginID string) ([]plugin.HostFolder, error)
	PluginHostFilters(ctx context.Context, pluginID string) ([]plugin.HostFilter, error)
	PluginHostEntries(ctx context.Context, pluginID string, q plugin.HostEntriesQuery) (plugin.HostEntriesResponse, error)
	PluginHostStats(ctx context.Context, pluginID string) (plugin.HostStats, error)
	PluginHostEntryIDs(ctx context.Context, pluginID string, q plugin.HostEntryIDsQuery) ([]string, error)
	PluginHostSemanticSearch(ctx context.Context, pluginID string, q plugin.HostSemanticSearchQuery) (plugin.HostSemanticSearchResponse, error)
	PluginHostSimilar(ctx context.Context, pluginID string, q plugin.HostSimilarQuery) (plugin.HostSimilarResponse, error)
	PluginHostEmbeddingStatus(ctx context.Context, pluginID string) (plugin.HostEmbeddingStatus, error)
	PluginHostTags(ctx context.Context, pluginID string, includeCandidates bool) ([]plugin.HostTag, error)
	PluginHostEntryTags(ctx context.Context, pluginID, entryID string) ([]plugin.HostEntryTag, error)
	PluginHostRecommendPreferences(ctx context.Context, pluginID string) (plugin.HostRecommendPreferences, error)
}

type hostDataFixture struct {
	svc     hostDataService
	reg     *plugin.Registry
	entries *servicemock.MockEntryService
	feeds   *repomock.MockFeedRepository
	folders *repomock.MockFolderRepository
	filters *repomock.MockFilterRepository
	grants  repository.PluginGrantRepository
}

const hostDataPluginID = "host-probe"

func newHostDataFixture(t *testing.T, declared, granted []string, recommend service.RecommendService, embedding ...service.EmbeddingService) *hostDataFixture {
	t.Helper()
	ctrl := gomock.NewController(t)
	db := testutil.NewTestDB(t)
	grants := repository.NewPluginGrantRepository(db)
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(fakePluginWithAction{
		action: fakeAction{id: "noop"},
		meta: plugin.Meta{
			ID:          hostDataPluginID,
			Permissions: declared,
		},
	}))
	if len(granted) > 0 {
		grantTestPermissions(t, grants, hostDataPluginID, granted...)
	}
	entries := servicemock.NewMockEntryService(ctrl)
	feeds := repomock.NewMockFeedRepository(ctrl)
	folders := repomock.NewMockFolderRepository(ctrl)
	filters := repomock.NewMockFilterRepository(ctrl)
	svc := service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub(),
		service.WithPluginGrantRepo(grants),
		service.WithPluginHostData(service.PluginHostDataDeps{
			Entries: entries, Feeds: feeds, Folders: folders, Filters: filters, Recommend: recommend,
			Embedding: firstEmbedding(embedding),
		}),
	)
	hd, ok := svc.(hostDataService)
	require.True(t, ok, "PluginService 应实现宿主只读数据接口")
	return &hostDataFixture{svc: hd, reg: reg, entries: entries, feeds: feeds, folders: folders, filters: filters, grants: grants}
}

func TestPluginHostData_PermissionGates(t *testing.T) {
	ctx := context.Background()
	// 声明了权限但尚未授权：全部 403；停用后同样拒绝。
	f := newHostDataFixture(t,
		[]string{plugin.PermissionFeedsRead, plugin.PermissionFiltersRead, plugin.PermissionEntriesFull},
		nil, nil)
	_, err := f.svc.PluginHostFeeds(ctx, hostDataPluginID)
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	_, err = f.svc.PluginHostFolders(ctx, hostDataPluginID)
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	_, err = f.svc.PluginHostFilters(ctx, hostDataPluginID)
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	_, err = f.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{View: "article"})
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	_, err = f.svc.PluginHostTags(ctx, hostDataPluginID, true)
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	_, err = f.svc.PluginHostEntryTags(ctx, hostDataPluginID, "1")
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	_, err = f.svc.PluginHostRecommendPreferences(ctx, hostDataPluginID)
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)

	// 未知插件。
	_, err = f.svc.PluginHostFeeds(ctx, "ghost")
	require.ErrorIs(t, err, service.ErrPluginNotFound)

	// 只授予 feeds:read：filters / entries 仍然 403。
	require.NoError(t, f.grants.Sync(ctx, hostDataPluginID, []repository.PluginGrant{{
		PluginID: hostDataPluginID, Kind: repository.PluginGrantKindCapability,
		Value: plugin.PermissionFeedsRead, Source: repository.PluginGrantSourceUser,
	}}))
	f.feeds.EXPECT().List(gomock.Any(), nil).Return(nil, nil)
	f.folders.EXPECT().List(gomock.Any()).Return(nil, nil)
	_, err = f.svc.PluginHostFeeds(ctx, hostDataPluginID)
	require.NoError(t, err)
	_, err = f.svc.PluginHostFolders(ctx, hostDataPluginID)
	require.NoError(t, err)
	_, err = f.svc.PluginHostFilters(ctx, hostDataPluginID)
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	_, err = f.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{View: "article"})
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	_, err = f.svc.PluginHostTags(ctx, hostDataPluginID, true)
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	_, err = f.svc.PluginHostRecommendPreferences(ctx, hostDataPluginID)
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)

	// entries:full 蕴含 entries:read。
	grantTestPermissions(t, f.grants, hostDataPluginID, plugin.PermissionEntriesFull)
	var gotParams service.EntryListParams
	f.entries.EXPECT().List(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, p service.EntryListParams) ([]model.Entry, error) {
			gotParams = p
			return nil, nil
		})
	f.entries.EXPECT().Count(gomock.Any(), gomock.Any()).Return(0, nil)
	resp, err := f.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{View: "article"})
	require.NoError(t, err)
	require.Empty(t, resp.Entries)
	tags, err := f.svc.PluginHostTags(ctx, hostDataPluginID, true)
	require.NoError(t, err)
	require.Empty(t, tags)
	entryTags, err := f.svc.PluginHostEntryTags(ctx, hostDataPluginID, "1")
	require.NoError(t, err)
	require.Empty(t, entryTags)
	prefs, err := f.svc.PluginHostRecommendPreferences(ctx, hostDataPluginID)
	require.NoError(t, err)
	require.Equal(t, 5, prefs.DailySourceCap)
	require.True(t, prefs.ExplorationEnabled)
	require.NotNil(t, gotParams.ContentType)
	require.Equal(t, "article", *gotParams.ContentType)

	// 停用插件后拒绝。
	require.True(t, f.reg.SetEnabled(hostDataPluginID, false))
	_, err = f.svc.PluginHostFeeds(ctx, hostDataPluginID)
	require.ErrorIs(t, err, service.ErrPluginDisabled)
}

func TestPluginHostData_FeedsFoldersFiltersOnlyPublicFields(t *testing.T) {
	ctx := context.Background()
	f := newHostDataFixture(t,
		[]string{plugin.PermissionFeedsRead, plugin.PermissionFiltersRead},
		[]string{plugin.PermissionFeedsRead, plugin.PermissionFiltersRead}, nil)

	folderID := int64(11)
	siteURL := "https://site.example"
	parentID := int64(5)
	f.feeds.EXPECT().List(gomock.Any(), nil).Return([]model.Feed{
		{ID: 101, Title: "Feed A", URL: "https://a.example/rss", SiteURL: &siteURL, FolderID: &folderID, Type: "article", SourceType: "rss"},
	}, nil)
	feeds, err := f.svc.PluginHostFeeds(ctx, hostDataPluginID)
	require.NoError(t, err)
	require.Len(t, feeds, 1)
	require.Equal(t, plugin.HostFeed{
		ID: "101", Title: "Feed A", URL: "https://a.example/rss", SiteURL: "https://site.example",
		FolderID: "11", Type: "article", SourceType: "rss",
	}, feeds[0])

	f.folders.EXPECT().List(gomock.Any()).Return([]model.Folder{
		{ID: 11, Name: "Tech", ParentID: &parentID},
		{ID: 5, Name: "Root"},
	}, nil)
	folders, err := f.svc.PluginHostFolders(ctx, hostDataPluginID)
	require.NoError(t, err)
	require.Equal(t, []plugin.HostFolder{{ID: "11", Name: "Tech", ParentID: "5"}, {ID: "5", Name: "Root"}}, folders)

	f.filters.EXPECT().List(gomock.Any()).Return([]model.Filter{
		{ID: 7, Name: "智能视图", Kind: model.FilterKindView, Enabled: true},
		{ID: 8, Name: "规则", Kind: model.FilterKindRule, Enabled: false},
	}, nil)
	filters, err := f.svc.PluginHostFilters(ctx, hostDataPluginID)
	require.NoError(t, err)
	require.Equal(t, []plugin.HostFilter{
		{ID: "7", Name: "智能视图", Kind: model.FilterKindView, Enabled: true},
		{ID: "8", Name: "规则", Kind: model.FilterKindRule, Enabled: false},
	}, filters)
}

type fakeRecommendService struct {
	entries []model.Entry
	calls   int
	limit   int
	offset  int
}

func (f *fakeRecommendService) ListRecommended(_ context.Context, limit, offset int, _ service.RecommendQuery) (*service.RecommendResult, error) {
	f.calls++
	f.limit = limit
	f.offset = offset
	return &service.RecommendResult{Entries: f.entries}, nil
}
func (f *fakeRecommendService) CountRecommended(context.Context, service.RecommendQuery) (*service.RecommendCountResult, error) {
	return &service.RecommendCountResult{}, nil
}
func (f *fakeRecommendService) ListRecommendedFolded(context.Context, int, int) (*service.RecommendFoldedResult, error) {
	return &service.RecommendFoldedResult{}, nil
}
func (f *fakeRecommendService) CountRecommendedFolded(context.Context) (int, error) { return 0, nil }
func (f *fakeRecommendService) DiagnoseEntry(context.Context, int64) (*service.RecommendDiagnosis, error) {
	return nil, nil
}

func hostStrPtr(s string) *string { return &s }

func TestPluginHostData_EntriesViewRecommendedAndContentGate(t *testing.T) {
	ctx := context.Background()
	pub := time.Date(2026, 12, 28, 8, 30, 0, 0, time.UTC)
	longContent := "<p>" + strings.Repeat("摘", 305) + "</p>"
	f := newHostDataFixture(t,
		[]string{plugin.PermissionEntriesRead, plugin.PermissionEntriesFull},
		[]string{plugin.PermissionEntriesFull}, nil)

	// 目标校验：零目标 / 多目标 / 未知视图。
	_, err := f.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{})
	require.ErrorIs(t, err, service.ErrInvalid)
	_, err = f.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{View: "article", FolderID: "1"})
	require.ErrorIs(t, err, service.ErrInvalid)
	_, err = f.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{View: "unknown"})
	require.ErrorIs(t, err, service.ErrInvalid)

	// recommended 未装配推荐服务：明确 503 语义错误。
	_, err = f.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{View: "recommended"})
	require.ErrorIs(t, err, service.ErrPluginHostDataRecommendUnavailable)

	// 7 个内置内容视图 key 都可查；article 按 ContentType + 默认上限 50 走 EntryService.List。
	for _, view := range plugin.HostViewKeys {
		if view == "recommended" {
			continue
		}
		view := view
		f.entries.EXPECT().List(gomock.Any(), gomock.Any()).DoAndReturn(
			func(_ context.Context, p service.EntryListParams) ([]model.Entry, error) {
				require.NotNil(t, p.ContentType)
				require.Equal(t, view, *p.ContentType)
				require.Equal(t, 50, p.Limit)
				return nil, nil
			})
		f.entries.EXPECT().Count(gomock.Any(), gomock.Any()).Return(0, nil)
		_, err := f.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{View: view})
		require.NoError(t, err)
	}

	// article 正常返回：摘要纯文本截断 300，full 时带 Content；时间转 UTC RFC3339。
	f.feeds.EXPECT().GetByIDs(gomock.Any(), gomock.Any()).Return([]model.Feed{{ID: 2, Title: "源二"}}, nil)
	f.entries.EXPECT().List(gomock.Any(), gomock.Any()).Return([]model.Entry{{
		ID: 9, FeedID: 2, Title: hostStrPtr("标题"), URL: hostStrPtr("https://e.example/9"),
		Author: hostStrPtr("作者"), PublishedAt: &pub,
		Content: hostStrPtr("<p>原始正文</p>"), ReadableContent: hostStrPtr(longContent),
		Read: true, Starred: true,
	}}, nil)
	f.entries.EXPECT().Count(gomock.Any(), gomock.Any()).Return(1, nil)
	resp, err := f.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{View: "article", Limit: 3})
	require.NoError(t, err)
	require.Equal(t, 1, resp.Total)
	got := resp.Entries
	require.Len(t, got, 1)
	require.Equal(t, plugin.HostEntry{
		ID: "9", FeedID: "2", FeedTitle: "源二", Title: "标题", URL: "https://e.example/9",
		Author: "作者", PublishedAt: "2026-12-28T08:30:00Z",
		Summary: strings.Repeat("摘", 300) + "…",
		Content: longContent,
		Read:    true, Starred: true,
	}, got[0])

	// recommended 走 RecommendService.ListRecommended(limit, 0)。
	rec := &fakeRecommendService{entries: []model.Entry{{ID: 21, FeedID: 2, Title: hostStrPtr("推荐条目"), Read: true, Starred: true}}}
	f2 := newHostDataFixture(t,
		[]string{plugin.PermissionEntriesRead, plugin.PermissionEntriesFull},
		[]string{plugin.PermissionEntriesRead}, rec)
	f2.feeds.EXPECT().GetByIDs(gomock.Any(), gomock.Any()).Return([]model.Feed{{ID: 2, Title: "源二"}}, nil)
	respRec, err := f2.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{View: "recommended", Limit: 999})
	require.NoError(t, err)
	gotRec := respRec.Entries
	require.Equal(t, 0, respRec.Total)
	require.Len(t, gotRec, 1)
	require.Equal(t, "21", gotRec[0].ID)
	require.Empty(t, gotRec[0].Content, "仅 entries:read 时不下发正文")
	require.True(t, gotRec[0].Read, "仅 entries:read 也下发已读状态")
	require.True(t, gotRec[0].Starred, "仅 entries:read 也下发星标状态")
	require.Equal(t, 1, rec.calls)
	require.Equal(t, 100, rec.limit, "limit 上限 100")
	require.Equal(t, 0, rec.offset)
}

func TestPluginHostData_EntriesFolderFilterAndFeedIDs(t *testing.T) {
	ctx := context.Background()
	f := newHostDataFixture(t,
		[]string{plugin.PermissionEntriesRead, plugin.PermissionFeedsRead, plugin.PermissionFiltersRead},
		[]string{plugin.PermissionEntriesRead, plugin.PermissionFeedsRead, plugin.PermissionFiltersRead}, nil)

	// folder：先校验存在，再按 FolderID 查条目（默认 limit 50）。
	f.folders.EXPECT().GetByID(gomock.Any(), int64(11)).Return(model.Folder{ID: 11, Name: "Tech"}, nil)
	f.entries.EXPECT().List(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, p service.EntryListParams) ([]model.Entry, error) {
			require.NotNil(t, p.FolderID)
			require.Equal(t, int64(11), *p.FolderID)
			require.Equal(t, 50, p.Limit)
			return nil, nil
		})
	f.entries.EXPECT().Count(gomock.Any(), gomock.Any()).Return(0, nil)
	_, err := f.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{FolderID: "11"})
	require.NoError(t, err)

	// folder 不存在 → ErrNotFound；非法 id → ErrInvalid。
	f.folders.EXPECT().GetByID(gomock.Any(), int64(99)).Return(model.Folder{}, repository.ErrNotFound)
	_, err = f.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{FolderID: "99"})
	require.ErrorIs(t, err, service.ErrNotFound)
	_, err = f.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{FolderID: "abc"})
	require.ErrorIs(t, err, service.ErrInvalid)

	// 智能文件夹（kind=view）：按 ViewID 查；普通规则（kind=rule）拒绝为 404。
	f.filters.EXPECT().GetByID(gomock.Any(), int64(7)).Return(model.Filter{ID: 7, Name: "Smart", Kind: model.FilterKindView}, nil)
	f.entries.EXPECT().List(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, p service.EntryListParams) ([]model.Entry, error) {
			require.NotNil(t, p.ViewID)
			require.Equal(t, int64(7), *p.ViewID)
			require.Nil(t, p.ContentType)
			return nil, nil
		})
	f.entries.EXPECT().Count(gomock.Any(), gomock.Any()).Return(0, nil)
	_, err = f.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{FilterID: "7"})
	require.NoError(t, err)

	f.filters.EXPECT().GetByID(gomock.Any(), int64(8)).Return(model.Filter{ID: 8, Name: "Rule", Kind: model.FilterKindRule}, nil)
	_, err = f.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{FilterID: "8"})
	require.ErrorIs(t, err, service.ErrNotFound)

	// feedIds：逐个订阅取（缺失订阅跳过）→ 去重 → 发布时间倒序（同刻 ID 倒序，nil 最后）→ 截断。
	t1 := time.Date(2026, 12, 27, 10, 0, 0, 0, time.UTC)
	t2 := time.Date(2026, 12, 28, 10, 0, 0, 0, time.UTC)
	f.entries.EXPECT().List(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, p service.EntryListParams) ([]model.Entry, error) {
			require.NotNil(t, p.FeedID)
			require.Equal(t, int64(1), *p.FeedID)
			require.Equal(t, 2, p.Limit)
			return []model.Entry{
				{ID: 100, FeedID: 1, Title: hostStrPtr("t1甲"), PublishedAt: &t1, Content: hostStrPtr("A")},
				{ID: 102, FeedID: 1, Title: hostStrPtr("t2"), PublishedAt: &t2, Content: hostStrPtr("C")},
			}, nil
		})
	f.entries.EXPECT().List(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, p service.EntryListParams) ([]model.Entry, error) {
			require.NotNil(t, p.FeedID)
			require.Equal(t, int64(2), *p.FeedID)
			return []model.Entry{
				{ID: 100, FeedID: 1, Title: hostStrPtr("duplicate")}, // 与订阅 1 重复的 ID 去重
				{ID: 103, FeedID: 2, Title: hostStrPtr("nil时间")},
				{ID: 101, FeedID: 2, Title: hostStrPtr("t1同刻ID小"), PublishedAt: &t1},
			}, nil
		})
	f.entries.EXPECT().List(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, p service.EntryListParams) ([]model.Entry, error) {
			require.NotNil(t, p.FeedID)
			require.Equal(t, int64(3), *p.FeedID)
			return nil, service.ErrNotFound // 订阅被删/查不到：跳过，不让整体失败
		})
	f.feeds.EXPECT().GetByIDs(gomock.Any(), gomock.Any()).Return([]model.Feed{
		{ID: 1, Title: "订阅一"}, {ID: 2, Title: "订阅二"},
	}, nil)
	respFeed, err := f.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{
		FeedIDs: []string{"1", "2", "2", "3"}, Limit: 2,
	})
	require.NoError(t, err)
	require.Equal(t, 0, respFeed.Total, "多订阅合并 Total 为 0")
	got := respFeed.Entries
	require.Len(t, got, 2)
	require.Equal(t, "102", got[0].ID)
	require.Equal(t, "订阅一", got[0].FeedTitle)
	require.Empty(t, got[0].Content, "entries:read 不带正文")
	require.Equal(t, "101", got[1].ID)
	require.Equal(t, "订阅二", got[1].FeedTitle)

	// 排序全序（不截断）：t2 > t1同刻较大ID > t1同刻较小ID > nil 时间。
	f2 := newHostDataFixture(t,
		[]string{plugin.PermissionEntriesRead},
		[]string{plugin.PermissionEntriesRead}, nil)
	f2.entries.EXPECT().List(gomock.Any(), gomock.Any()).Return([]model.Entry{
		{ID: 103, FeedID: 1}, {ID: 101, FeedID: 1, PublishedAt: &t1},
		{ID: 100, FeedID: 1, PublishedAt: &t1}, {ID: 102, FeedID: 1, PublishedAt: &t2},
	}, nil)
	f2.feeds.EXPECT().GetByIDs(gomock.Any(), gomock.Any()).Return(nil, errors.New("忽略"))
	f2.entries.EXPECT().Count(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, p service.EntryListParams) (int, error) {
			require.NotNil(t, p.FeedID)
			require.Equal(t, int64(1), *p.FeedID)
			return 4, nil
		})
	respSingle, err := f2.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{FeedIDs: []string{"1"}, Limit: 10})
	require.NoError(t, err)
	require.Equal(t, 4, respSingle.Total)
	got = respSingle.Entries
	require.Equal(t, []string{"102", "101", "100", "103"}, []string{got[0].ID, got[1].ID, got[2].ID, got[3].ID})

	// feedIds 超过 100 个订阅拒绝。
	tooMany := make([]string, 101)
	for i := range tooMany {
		tooMany[i] = strconv.Itoa(i + 1)
	}
	_, err = f2.svc.PluginHostEntries(ctx, hostDataPluginID, plugin.HostEntriesQuery{FeedIDs: tooMany})
	require.ErrorIs(t, err, service.ErrInvalid)
}

func firstEmbedding(list []service.EmbeddingService) service.EmbeddingService {
	if len(list) == 0 {
		return nil
	}
	return list[0]
}

// hostEmbeddingStub 只实现宿主语义接口用到的方法；嵌入接口其余方法不会被调用。
type hostEmbeddingStub struct {
	service.EmbeddingService
	status   service.EmbeddingStatus
	searchFn func(ctx context.Context, params service.SemanticSearchParams) (service.SemanticSearchResult, error)
	similar  service.SemanticSearchResult
}

func (h *hostEmbeddingStub) Status(context.Context) service.EmbeddingStatus { return h.status }
func (h *hostEmbeddingStub) Search(ctx context.Context, p service.SemanticSearchParams) (service.SemanticSearchResult, error) {
	return h.searchFn(ctx, p)
}
func (h *hostEmbeddingStub) Similar(context.Context, int64, int) (service.SemanticSearchResult, error) {
	return h.similar, nil
}

func TestPluginHostData_SemanticSearchSimilarAndStatus(t *testing.T) {
	ctx := context.Background()
	title := "猫咪饮食指南"
	pub := time.Now().UTC().Truncate(time.Second)
	stub := &hostEmbeddingStub{
		status: service.EmbeddingStatus{
			Configured: true, Ready: true, Source: "ai", ProviderName: "FakeEmbed", Model: "fake-embed",
			Dim: 4, Embedded: 12, Pending: 0, ScopeDays: 30, MaxEntries: 500,
		},
		searchFn: func(_ context.Context, p service.SemanticSearchParams) (service.SemanticSearchResult, error) {
			require.Equal(t, "猫", p.Query)
			require.Equal(t, 5, p.Limit)
			require.True(t, p.UnreadOnly)
			return service.SemanticSearchResult{
				Total: 1,
				Hits:  []service.SemanticSearchHit{{Entry: model.Entry{ID: 11, FeedID: 2, Title: &title, PublishedAt: &pub}, Score: 0.8766}},
			}, nil
		},
		similar: service.SemanticSearchResult{Hits: []service.SemanticSearchHit{{Entry: model.Entry{ID: 12, FeedID: 2, Title: &title}, Score: 0.5432}}},
	}
	f := newHostDataFixture(t, []string{plugin.PermissionEntriesRead}, []string{plugin.PermissionEntriesRead}, nil, stub)

	f.feeds.EXPECT().GetByIDs(gomock.Any(), gomock.Any()).Return([]model.Feed{{ID: 2, Title: "宠物"}}, nil).Times(2)

	resp, err := f.svc.PluginHostSemanticSearch(ctx, hostDataPluginID, plugin.HostSemanticSearchQuery{Query: " 猫 ", Limit: 5, UnreadOnly: true})
	require.NoError(t, err)
	require.Equal(t, "semantic", resp.Mode)
	require.Empty(t, resp.Fallback)
	require.Equal(t, 1, resp.Total)
	require.Len(t, resp.Hits, 1)
	require.Equal(t, "11", resp.Hits[0].Entry.ID)
	require.Equal(t, "宠物", resp.Hits[0].Entry.FeedTitle)
	require.InDelta(t, 0.877, resp.Hits[0].Similarity, 1e-9)

	similar, err := f.svc.PluginHostSimilar(ctx, hostDataPluginID, plugin.HostSimilarQuery{EntryID: "11", Limit: 3})
	require.NoError(t, err)
	require.Equal(t, "11", similar.EntryID)
	require.Len(t, similar.Hits, 1)
	require.InDelta(t, 0.543, similar.Hits[0].Similarity, 1e-9)

	st, err := f.svc.PluginHostEmbeddingStatus(ctx, hostDataPluginID)
	require.NoError(t, err)
	require.True(t, st.Configured)
	require.True(t, st.Ready)
	require.Equal(t, "ai", st.Source)
	require.Equal(t, "fake-embed", st.Model)
	require.Equal(t, 12, st.Embedded)
	require.Equal(t, 4, st.Dim)
}

func TestPluginHostData_SemanticFallbackAndUnavailable(t *testing.T) {
	ctx := context.Background()
	stub := &hostEmbeddingStub{
		searchFn: func(context.Context, service.SemanticSearchParams) (service.SemanticSearchResult, error) {
			return service.SemanticSearchResult{}, errors.New("upstream secret stack trace")
		},
	}
	f := newHostDataFixture(t, []string{plugin.PermissionEntriesRead}, []string{plugin.PermissionEntriesRead}, nil, stub)
	title := "猫粮"
	f.entries.EXPECT().Search(gomock.Any(), "猫粮", gomock.Any()).Return([]model.Entry{{ID: 7, FeedID: 2, Title: &title}}, nil)
	f.feeds.EXPECT().GetByIDs(gomock.Any(), gomock.Any()).Return(nil, nil)

	resp, err := f.svc.PluginHostSemanticSearch(ctx, hostDataPluginID, plugin.HostSemanticSearchQuery{Query: "猫粮", Limit: 5})
	require.NoError(t, err)
	require.Equal(t, "keyword", resp.Mode)
	require.Equal(t, "keyword", resp.Fallback)
	require.Equal(t, "unavailable", resp.FallbackReason, "不应透传上游原始错误文本")
	require.Len(t, resp.Hits, 1)
	require.Zero(t, resp.Hits[0].Similarity)

	// 未装配 embedding：状态为 not_configured，找相似明确不可用，语义搜索回退关键词。
	f2 := newHostDataFixture(t, []string{plugin.PermissionEntriesRead}, []string{plugin.PermissionEntriesRead}, nil)
	st, err := f2.svc.PluginHostEmbeddingStatus(ctx, hostDataPluginID)
	require.NoError(t, err)
	require.False(t, st.Configured)
	require.Equal(t, "not_configured", st.Reason)
	_, err = f2.svc.PluginHostSimilar(ctx, hostDataPluginID, plugin.HostSimilarQuery{EntryID: "7"})
	require.ErrorIs(t, err, service.ErrPluginHostDataSemanticUnavailable)

	// 未授权 entries:read 时三个入口都拒绝。
	f3 := newHostDataFixture(t, []string{plugin.PermissionEntriesRead}, nil, nil, stub)
	_, err = f3.svc.PluginHostSemanticSearch(ctx, hostDataPluginID, plugin.HostSemanticSearchQuery{Query: "猫"})
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	_, err = f3.svc.PluginHostSimilar(ctx, hostDataPluginID, plugin.HostSimilarQuery{EntryID: "7"})
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	_, err = f3.svc.PluginHostEmbeddingStatus(ctx, hostDataPluginID)
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
}
