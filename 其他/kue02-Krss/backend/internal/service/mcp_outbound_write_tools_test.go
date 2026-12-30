package service_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strconv"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
	"krss/backend/internal/service/mcp"
	servicemock "krss/backend/internal/service/mock"
	"krss/backend/pkg/network"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"
)

// ---------------------------------------------------------------------------
// issue #20：MCP 写工具（add_feed / refresh_feed / mark_all_read /
// summarize_entry / translate_entry / list_rules / create_rule）测试。
// ---------------------------------------------------------------------------

const writeTestRSS = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0">
<channel>
<title>写入测试订阅</title>
<link>https://example.com</link>
<description>Desc</description>
<item>
  <title>Item 1</title>
  <link>https://example.com/1</link>
  <description>Content 1</description>
</item>
</channel>
</rss>`

type writeFixture struct {
	outbound   service.MCPOutboundService
	db         *sql.DB
	feedRepo   repository.FeedRepository
	folderRepo repository.FolderRepository
	entryRepo  repository.EntryRepository
	filterRepo repository.FilterRepository
	settings   repository.SettingsRepository
}

func newWriteFixture(t *testing.T) *writeFixture {
	t.Helper()
	conn := testutil.NewTestDB(t)

	settingsRepo := repository.NewSettingsRepository(conn)
	feedRepo := repository.NewFeedRepository(conn)
	folderRepo := repository.NewFolderRepository(conn)
	entryRepo := repository.NewEntryRepository(conn)
	filterRepo := repository.NewFilterRepository(conn)

	entryService := service.NewEntryService(entryRepo, feedRepo, folderRepo, filterRepo)
	outbound := service.NewMCPOutboundService(settingsRepo, entryService, feedRepo, folderRepo)

	return &writeFixture{
		outbound:   outbound,
		db:         conn,
		feedRepo:   feedRepo,
		folderRepo: folderRepo,
		entryRepo:  entryRepo,
		filterRepo: filterRepo,
		settings:   settingsRepo,
	}
}

func (f *writeFixture) enableWrite(t *testing.T, ctx context.Context) {
	t.Helper()
	_, err := f.outbound.UpdateOptions(ctx, true, true, "")
	require.NoError(t, err)
}

func decodeResult(t *testing.T, result mcp.CallToolResult) map[string]any {
	t.Helper()
	var payload map[string]any
	require.NoError(t, json.Unmarshal(result.StructuredContent, &payload))
	return payload
}

func intPayload(t *testing.T, v any) int {
	t.Helper()
	switch n := v.(type) {
	case float64:
		return int(n)
	case int:
		return n
	default:
		t.Fatalf("not a number: %v", v)
		return 0
	}
}

// 写开关关闭时：7 个新工具都不在清单里，直接调用也被拒。
func TestOutboundWrite_GatedWhenDisabled(t *testing.T) {
	f := newWriteFixture(t)
	ctx := context.Background()

	names := toolNames(f.outbound.Tools(ctx))
	for _, name := range []string{"add_feed", "refresh_feed", "mark_all_read", "summarize_entry", "translate_entry", "list_rules", "create_rule"} {
		require.NotContains(t, names, name)
		_, err := f.outbound.CallTool(ctx, name, map[string]any{})
		require.Error(t, err)
		require.Contains(t, err.Error(), "写操作未开启")
	}
}

// ---------------------------------------------------------------------------
// add_feed
// ---------------------------------------------------------------------------

func TestOutboundWrite_AddFeed_HappyAndErrors(t *testing.T) {
	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/rss+xml")
		_, _ = w.Write([]byte(writeTestRSS))
	}))
	defer server.Close()

	clientFactory := network.NewClientFactoryForTest(&http.Client{})
	feedSvc := service.NewFeedService(f.feedRepo, f.folderRepo, f.entryRepo, nil, nil, clientFactory, nil, nil)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(feedSvc, nil, nil, nil)

	// happy path
	result, err := f.outbound.CallTool(ctx, "add_feed", map[string]any{"url": server.URL})
	require.NoError(t, err)
	payload := decodeResult(t, result)
	require.Equal(t, "写入测试订阅", payload["title"])
	require.Equal(t, server.URL, payload["url"])
	require.Equal(t, "article", payload["type"])
	require.NotEmpty(t, payload["id"])

	// 重复 URL → 明确冲突错误
	_, err = f.outbound.CallTool(ctx, "add_feed", map[string]any{"url": server.URL})
	require.Error(t, err)
	require.Contains(t, err.Error(), "已存在")

	// 非法 URL
	_, err = f.outbound.CallTool(ctx, "add_feed", map[string]any{"url": "not-a-url"})
	require.Error(t, err)

	// 非法 feedType（没进 service 就被拦）
	_, err = f.outbound.CallTool(ctx, "add_feed", map[string]any{"url": server.URL + "/x", "feedType": "nope"})
	require.Error(t, err)
	require.Contains(t, err.Error(), "feedType")

	// 缺少 url
	_, err = f.outbound.CallTool(ctx, "add_feed", map[string]any{})
	require.Error(t, err)
}

func TestOutboundWrite_AddFeed_FolderTypeMismatch(t *testing.T) {
	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	// 文件夹是 picture 类型，订阅按 article 归入 → service 拒。
	folderID := testutil.SeedFolder(t, f.db, "图册", nil, "picture")
	clientFactory := network.NewClientFactoryForTest(&http.Client{})
	feedSvc := service.NewFeedService(f.feedRepo, f.folderRepo, f.entryRepo, nil, nil, clientFactory, nil, nil)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(feedSvc, nil, nil, nil)

	_, err := f.outbound.CallTool(ctx, "add_feed", map[string]any{
		"url":      "https://example.com/rss-mismatch",
		"folderId": strconv.FormatInt(folderID, 10),
		"feedType": "article",
	})
	require.Error(t, err)
}

// ---------------------------------------------------------------------------
// refresh_feed
// ---------------------------------------------------------------------------

func TestOutboundWrite_RefreshFeed(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	feedID := testutil.SeedFeed(t, f.db, model.Feed{Title: "F", URL: "https://example.com/feed"})

	refresh := servicemock.NewMockRefreshService(ctrl)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(nil, refresh, nil, nil)

	// 全量刷新
	refresh.EXPECT().IsRefreshing().Return(false)
	allStarted := make(chan struct{})
	refresh.EXPECT().RefreshAll(gomock.Any()).DoAndReturn(func(context.Context) error {
		close(allStarted)
		return nil
	})
	result, err := f.outbound.CallTool(ctx, "refresh_feed", nil)
	require.NoError(t, err)
	payload := decodeResult(t, result)
	require.Equal(t, true, payload["started"])
	require.Equal(t, "all", payload["scope"])
	waitForSignal(t, allStarted)

	// 指定订阅（普通刷新）
	refresh.EXPECT().IsRefreshing().Return(false)
	oneStarted := make(chan struct{})
	refresh.EXPECT().RefreshFeeds(gomock.Any(), []int64{feedID}).DoAndReturn(func(context.Context, []int64) error {
		close(oneStarted)
		return nil
	})
	result, err = f.outbound.CallTool(ctx, "refresh_feed", map[string]any{"feedId": strconv.FormatInt(feedID, 10)})
	require.NoError(t, err)
	payload = decodeResult(t, result)
	require.Equal(t, "feed", payload["scope"])
	require.Equal(t, strconv.FormatInt(feedID, 10), payload["feedId"])
	waitForSignal(t, oneStarted)

	// 强制刷新走 Force 路径
	refresh.EXPECT().IsRefreshing().Return(false)
	forceStarted := make(chan struct{})
	refresh.EXPECT().ForceRefreshFeeds(gomock.Any(), []int64{feedID}).DoAndReturn(func(context.Context, []int64) error {
		close(forceStarted)
		return nil
	})
	_, err = f.outbound.CallTool(ctx, "refresh_feed", map[string]any{"feedId": strconv.FormatInt(feedID, 10), "force": true})
	require.NoError(t, err)
	waitForSignal(t, forceStarted)

	// 已在刷新 → 明确错误
	refresh.EXPECT().IsRefreshing().Return(true)
	_, err = f.outbound.CallTool(ctx, "refresh_feed", nil)
	require.Error(t, err)
	require.Contains(t, err.Error(), "refresh already in progress")

	// 订阅不存在
	refresh.EXPECT().IsRefreshing().Return(false)
	_, err = f.outbound.CallTool(ctx, "refresh_feed", map[string]any{"feedId": "999999999"})
	require.Error(t, err)
}

// ---------------------------------------------------------------------------
// mark_all_read
// ---------------------------------------------------------------------------

func TestOutboundWrite_MarkAllRead_PreviewAndConfirm(t *testing.T) {
	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	feedID := testutil.SeedFeed(t, f.db, model.Feed{Title: "F", URL: "https://example.com/feed"})
	old := testutil.SeedEntry(t, f.db, model.Entry{
		FeedID: feedID, Title: stringPtr("old"), Read: false,
		PublishedAt: timePtr(time.Date(2026, 1, 1, 8, 0, 0, 0, time.UTC)),
	})
	recent := testutil.SeedEntry(t, f.db, model.Entry{
		FeedID: feedID, Title: stringPtr("recent"), Read: false,
		PublishedAt: timePtr(time.Date(2026, 12, 20, 8, 0, 0, 0, time.UTC)),
	})

	// 预览：不改库，命中 2 条未读
	result, err := f.outbound.CallTool(ctx, "mark_all_read", map[string]any{})
	require.NoError(t, err)
	payload := decodeResult(t, result)
	require.Equal(t, true, payload["preview"])
	require.Equal(t, 2, intPayload(t, payload["count"]))

	// 时间范围：只标 N 天前的 → 只命中 old
	result, err = f.outbound.CallTool(ctx, "mark_all_read", map[string]any{"olderThanDays": float64(30)})
	require.NoError(t, err)
	payload = decodeResult(t, result)
	require.Equal(t, 1, intPayload(t, payload["count"]))

	// confirm=false 后两条仍是未读
	entries, err := f.entryRepo.List(ctx, repository.EntryListFilter{})
	require.NoError(t, err)
	for _, e := range entries {
		require.False(t, e.Read)
	}

	// 执行：按时间范围把 old 标掉
	result, err = f.outbound.CallTool(ctx, "mark_all_read", map[string]any{"olderThanDays": float64(30), "confirm": true})
	require.NoError(t, err)
	payload = decodeResult(t, result)
	require.Equal(t, false, payload["preview"])
	require.Equal(t, 1, intPayload(t, payload["affectedCount"]))

	entries, err = f.entryRepo.List(ctx, repository.EntryListFilter{})
	require.NoError(t, err)
	readByID := map[int64]bool{}
	for _, e := range entries {
		readByID[e.ID] = e.Read
	}
	require.True(t, readByID[old])
	require.False(t, readByID[recent])

	// 非法 olderThanDays
	_, err = f.outbound.CallTool(ctx, "mark_all_read", map[string]any{"olderThanDays": 0})
	require.Error(t, err)
}

func TestOutboundWrite_MarkAllRead_ByFeedAndView(t *testing.T) {
	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	feedA := testutil.SeedFeed(t, f.db, model.Feed{Title: "A", URL: "https://example.com/a"})
	feedB := testutil.SeedFeed(t, f.db, model.Feed{Title: "B", URL: "https://example.com/b"})
	entryA := testutil.SeedEntry(t, f.db, model.Entry{FeedID: feedA, Title: stringPtr("A1"), Read: false})
	entryB := testutil.SeedEntry(t, f.db, model.Entry{FeedID: feedB, Title: stringPtr("B1"), Read: false})

	// 按订阅过滤预览
	result, err := f.outbound.CallTool(ctx, "mark_all_read", map[string]any{"feedId": strconv.FormatInt(feedA, 10)})
	require.NoError(t, err)
	require.Equal(t, 1, intPayload(t, decodeResult(t, result)["count"]))

	// 建一个作用域 = feedA 的空条件视图
	view, err := f.filterRepo.Create(ctx, model.Filter{
		Name:      "视图 A",
		Enabled:   true,
		Kind:      model.FilterKindView,
		ScopeType: model.FilterScopeFeed,
		ScopeID:   &feedA,
	})
	require.NoError(t, err)

	// 按视图过滤预览：只命中 feedA 的条目
	result, err = f.outbound.CallTool(ctx, "mark_all_read", map[string]any{"viewId": strconv.FormatInt(view.ID, 10)})
	require.NoError(t, err)
	require.Equal(t, 1, intPayload(t, decodeResult(t, result)["count"]))

	// 视图执行
	result, err = f.outbound.CallTool(ctx, "mark_all_read", map[string]any{"viewId": strconv.FormatInt(view.ID, 10), "confirm": true})
	require.NoError(t, err)
	require.Equal(t, 1, intPayload(t, decodeResult(t, result)["affectedCount"]))

	entries, err := f.entryRepo.List(ctx, repository.EntryListFilter{})
	require.NoError(t, err)
	readByID := map[int64]bool{}
	for _, e := range entries {
		readByID[e.ID] = e.Read
	}
	require.True(t, readByID[entryA])
	require.False(t, readByID[entryB])
}

// ---------------------------------------------------------------------------
// summarize_entry / translate_entry
// ---------------------------------------------------------------------------

func TestOutboundWrite_SummarizeEntry(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	entryID := testutil.SeedEntry(t, f.db, model.Entry{
		FeedID:  testutil.SeedFeed(t, f.db, model.Feed{Title: "F", URL: "https://example.com/feed"}),
		Title:   stringPtr("标题"),
		Content: stringPtr("<p>正文内容，足够总结一段。</p>"),
	})
	ai := servicemock.NewMockAIService(ctrl)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(nil, nil, nil, ai)

	// 缓存命中：不再调用生成
	ai.EXPECT().GetCachedSummary(gomock.Any(), entryID, false).Return(&model.AISummary{Summary: "缓存摘要"}, nil)
	ai.EXPECT().GetSummaryStatuses(gomock.Any(), []int64{entryID}, false).
		Return(map[int64]model.AISummaryStatus{}, nil)
	result, err := f.outbound.CallTool(ctx, "summarize_entry", map[string]any{"entryId": strconv.FormatInt(entryID, 10)})
	require.NoError(t, err)
	payload := decodeResult(t, result)
	require.Equal(t, true, payload["cached"])
	require.Equal(t, "缓存摘要", payload["summary"])
	require.NotContains(t, payload, "provider")
	require.NotContains(t, payload, "model")

	// 未命中：走流式生成，收尾落缓存/状态
	ai.EXPECT().GetCachedSummary(gomock.Any(), entryID, false).Return(nil, nil)
	textCh := make(chan string, 1)
	errCh := make(chan error, 1)
	textCh <- "生成的摘要"
	close(textCh)
	close(errCh)
	ai.EXPECT().Summarize(gomock.Any(), entryID, gomock.Any(), "标题", false).Return(textCh, errCh, nil)
	ai.EXPECT().SaveSummary(gomock.Any(), entryID, false, "生成的摘要").Return(nil)
	ai.EXPECT().FinishSummary(gomock.Any(), entryID, false, "").Return(nil)

	result, err = f.outbound.CallTool(ctx, "summarize_entry", map[string]any{"entryId": strconv.FormatInt(entryID, 10)})
	require.NoError(t, err)
	payload = decodeResult(t, result)
	require.Equal(t, false, payload["cached"])
	require.Equal(t, "生成的摘要", payload["summary"])
}

func TestOutboundWrite_SummarizeEntry_EmptyAndNoAI(t *testing.T) {
	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	// 无 AI 依赖 → 明确错误
	_, err := f.outbound.CallTool(ctx, "summarize_entry", map[string]any{"entryId": "1"})
	require.Error(t, err)
	require.Contains(t, err.Error(), "AI 服务未配置")

	entryID := testutil.SeedEntry(t, f.db, model.Entry{
		FeedID:  testutil.SeedFeed(t, f.db, model.Feed{Title: "F", URL: "https://example.com/feed"}),
		Title:   stringPtr("空正文"),
		Content: stringPtr(""),
	})

	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	ai := servicemock.NewMockAIService(ctrl)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(nil, nil, nil, ai)
	ai.EXPECT().GetCachedSummary(gomock.Any(), entryID, false).Return(nil, nil)

	_, err = f.outbound.CallTool(ctx, "summarize_entry", map[string]any{"entryId": strconv.FormatInt(entryID, 10)})
	require.Error(t, err)
	require.Contains(t, err.Error(), "正文")
}

func TestOutboundWrite_TranslateEntry(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	entryID := testutil.SeedEntry(t, f.db, model.Entry{
		FeedID:  testutil.SeedFeed(t, f.db, model.Feed{Title: "F", URL: "https://example.com/feed"}),
		Title:   stringPtr("标题"),
		Content: stringPtr("<p>原文段落。</p>"),
	})
	ai := servicemock.NewMockAIService(ctrl)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(nil, nil, nil, ai)

	// 缓存命中
	ai.EXPECT().GetCachedTranslation(gomock.Any(), entryID, false).Return(&model.AITranslation{Content: "<p>缓存译文</p>"}, nil)
	ai.EXPECT().GetTranslationStatuses(gomock.Any(), []int64{entryID}, false).
		Return(map[int64]model.AITranslationStatus{}, nil)
	result, err := f.outbound.CallTool(ctx, "translate_entry", map[string]any{"entryId": strconv.FormatInt(entryID, 10)})
	require.NoError(t, err)
	payload := decodeResult(t, result)
	require.Equal(t, true, payload["cached"])
	require.Equal(t, "<p>缓存译文</p>", payload["content"])
	require.NotContains(t, payload, "provider")
	require.NotContains(t, payload, "model")

	// 未命中：分块翻译，按顺序拼回
	ai.EXPECT().GetCachedTranslation(gomock.Any(), entryID, false).Return(nil, nil)
	infos := []service.TranslateBlockInfo{
		{Index: 0, HTML: "<p>第一段</p>", NeedTranslate: true},
		{Index: 1, HTML: "<p>第二段</p>", NeedTranslate: false},
	}
	resCh := make(chan service.TranslateBlockResult, 2)
	resCh <- service.TranslateBlockResult{Index: 0, HTML: "<p>译文第一段</p>"}
	close(resCh)
	errCh := make(chan error, 1)
	close(errCh)
	ai.EXPECT().TranslateBlocks(gomock.Any(), entryID, gomock.Any(), "标题", false).Return(infos, resCh, errCh, nil)

	result, err = f.outbound.CallTool(ctx, "translate_entry", map[string]any{"entryId": strconv.FormatInt(entryID, 10)})
	require.NoError(t, err)
	payload = decodeResult(t, result)
	require.Equal(t, false, payload["cached"])
	require.Equal(t, "<p>译文第一段</p><p>第二段</p>", payload["content"])
}

// ---------------------------------------------------------------------------
// list_rules / create_rule
// ---------------------------------------------------------------------------

func TestOutboundWrite_ListRules(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	filters := servicemock.NewMockFilterService(ctrl)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(nil, nil, filters, nil)

	rule := model.Filter{ID: 1, Name: "静音广告", Kind: model.FilterKindRule, Enabled: true, ScopeType: model.FilterScopeAll, MatchCount: 3}
	view := model.Filter{ID: 2, Name: "图片视图", Kind: model.FilterKindView, Enabled: true, ScopeType: model.FilterScopeView, ScopeView: "picture"}
	filters.EXPECT().List(gomock.Any()).Return([]model.Filter{rule, view}, nil).Times(2)

	// 默认只列规则
	result, err := f.outbound.CallTool(ctx, "list_rules", nil)
	require.NoError(t, err)
	payload := decodeResult(t, result)
	require.Equal(t, 1, intPayload(t, payload["count"]))

	// all 全列
	result, err = f.outbound.CallTool(ctx, "list_rules", map[string]any{"kind": "all"})
	require.NoError(t, err)
	payload = decodeResult(t, result)
	require.Equal(t, 2, intPayload(t, payload["count"]))

	// 非法 kind
	_, err = f.outbound.CallTool(ctx, "list_rules", map[string]any{"kind": "bogus"})
	require.Error(t, err)
}

func TestOutboundWrite_CreateRule(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	filters := servicemock.NewMockFilterService(ctrl)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(nil, nil, filters, nil)

	created := model.Filter{ID: 7, Name: "新规则", Kind: model.FilterKindRule, Enabled: true, ScopeType: model.FilterScopeAll, MatchCount: 0}
	filters.EXPECT().Create(gomock.Any(), gomock.Any()).Return(created, nil)

	result, err := f.outbound.CallTool(ctx, "create_rule", map[string]any{
		"name": "新规则",
		"conditions": []any{
			map[string]any{"field": "title", "operator": "contains", "value": "AI"},
		},
	})
	require.NoError(t, err)
	payload := decodeResult(t, result)
	require.Equal(t, "7", payload["id"])
	require.Equal(t, "rule", payload["kind"])

	// 缺 name → 拦在 service 之前
	_, err = f.outbound.CallTool(ctx, "create_rule", map[string]any{})
	require.Error(t, err)
	require.Contains(t, err.Error(), "name")
}

func TestOutboundWrite_CreateRule_ScopeIds(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	filters := servicemock.NewMockFilterService(ctrl)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(nil, nil, filters, nil)

	var captured service.FilterWriteParams
	filters.EXPECT().Create(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, p service.FilterWriteParams) (model.Filter, error) {
			captured = p
			return model.Filter{
				ID: 9, Name: p.Name, Kind: model.FilterKindRule, Enabled: true,
				ScopeType: p.ScopeType, ScopeID: p.ScopeID, ScopeIDs: p.ScopeIDs,
			}, nil
		},
	)

	// scopeIds 接受数字数组与数字字符串元素；scopeId 接受数字字符串。
	result, err := f.outbound.CallTool(ctx, "create_rule", map[string]any{
		"name":      "多选规则",
		"scopeType": "feed",
		"scopeId":  "101",
		"scopeIds": []any{float64(101), float64(102), "103"},
	})
	require.NoError(t, err)
	require.Equal(t, []int64{101, 102, 103}, captured.ScopeIDs)
	require.NotNil(t, captured.ScopeID)
	require.Equal(t, int64(101), *captured.ScopeID)

	payload := decodeResult(t, result)
	require.Equal(t, "9", payload["id"])
	require.Equal(t, []any{float64(101), float64(102), float64(103)}, payload["scopeIds"])
}

func TestOutboundWrite_CreateRule_ScopeIdsInvalid(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	filters := servicemock.NewMockFilterService(ctrl)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(nil, nil, filters, nil)
	filters.EXPECT().Create(gomock.Any(), gomock.Any()).Times(0)

	// 非数字元素 → 明确报错，不落到 service。
	_, err := f.outbound.CallTool(ctx, "create_rule", map[string]any{
		"name":     "坏规则",
		"scopeIds": []any{"abc", float64(-1)},
	})
	require.Error(t, err)
	require.Contains(t, err.Error(), "scopeIds")

	// scopeIds 不是数组 → 报错。
	_, err = f.outbound.CallTool(ctx, "create_rule", map[string]any{
		"name":     "坏规则",
		"scopeIds": "101,102",
	})
	require.Error(t, err)
	require.Contains(t, err.Error(), "scopeIds")
}

func TestOutboundWrite_SummarizeEntry_CacheHitModelInfo(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	entryID := testutil.SeedEntry(t, f.db, model.Entry{
		FeedID:  testutil.SeedFeed(t, f.db, model.Feed{Title: "F", URL: "https://example.com/feed"}),
		Title:   stringPtr("标题"),
		Content: stringPtr("<p>正文内容，足够总结一段。</p>"),
	})
	ai := servicemock.NewMockAIService(ctrl)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(nil, nil, nil, ai)

	ai.EXPECT().GetCachedSummary(gomock.Any(), entryID, false).Return(&model.AISummary{Summary: "缓存摘要"}, nil)
	ai.EXPECT().GetSummaryStatuses(gomock.Any(), []int64{entryID}, false).Return(
		map[int64]model.AISummaryStatus{
			entryID: {Status: "done", Provider: "OpenAI", Model: "gpt-4o-mini"},
		}, nil)

	result, err := f.outbound.CallTool(ctx, "summarize_entry", map[string]any{"entryId": strconv.FormatInt(entryID, 10)})
	require.NoError(t, err)
	payload := decodeResult(t, result)
	require.Equal(t, "缓存摘要", payload["summary"])
	require.Equal(t, "OpenAI", payload["provider"])
	require.Equal(t, "gpt-4o-mini", payload["model"])
}

func TestOutboundWrite_TranslateEntry_CacheHitModelInfo(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	entryID := testutil.SeedEntry(t, f.db, model.Entry{
		FeedID:  testutil.SeedFeed(t, f.db, model.Feed{Title: "F", URL: "https://example.com/feed"}),
		Title:   stringPtr("标题"),
		Content: stringPtr("<p>原文段落。</p>"),
	})
	ai := servicemock.NewMockAIService(ctrl)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(nil, nil, nil, ai)

	ai.EXPECT().GetCachedTranslation(gomock.Any(), entryID, false).Return(&model.AITranslation{Content: "<p>缓存译文</p>"}, nil)
	ai.EXPECT().GetTranslationStatuses(gomock.Any(), []int64{entryID}, false).Return(
		map[int64]model.AITranslationStatus{
			entryID: {Status: "done", Service: "模型", Provider: "DeepL", Model: "deepl-translate"},
		}, nil)

	result, err := f.outbound.CallTool(ctx, "translate_entry", map[string]any{"entryId": strconv.FormatInt(entryID, 10)})
	require.NoError(t, err)
	payload := decodeResult(t, result)
	require.Equal(t, "<p>缓存译文</p>", payload["content"])
	require.Equal(t, "DeepL", payload["provider"])
	require.Equal(t, "deepl-translate", payload["model"])
}

// ---------------------------------------------------------------------------
// 测试辅助
// ---------------------------------------------------------------------------

// mustEntryService 从 fixture 取一个真实 EntryService（写工具的条目读取/标读走它）。
func mustEntryService(f *writeFixture) service.EntryService {
	return service.NewEntryService(f.entryRepo, f.feedRepo, f.folderRepo, f.filterRepo)
}

func waitForSignal(t *testing.T, ch <-chan struct{}) {
	t.Helper()
	select {
	case <-ch:
	case <-time.After(2 * time.Second):
		t.Fatal("等待后台任务信号超时")
	}
}

// ---------------------------------------------------------------------------
// 独立审查补充：边界与错误路径
// ---------------------------------------------------------------------------

func TestOutboundWrite_MarkAllRead_BeforeCutoff(t *testing.T) {
	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	feedID := testutil.SeedFeed(t, f.db, model.Feed{Title: "F", URL: "https://example.com/feed"})
	old := testutil.SeedEntry(t, f.db, model.Entry{
		FeedID: feedID, Title: stringPtr("old"), Read: false,
		PublishedAt: timePtr(time.Date(2026, 1, 1, 8, 0, 0, 0, time.UTC)),
	})
	recent := testutil.SeedEntry(t, f.db, model.Entry{
		FeedID: feedID, Title: stringPtr("recent"), Read: false,
		PublishedAt: timePtr(time.Date(2026, 12, 20, 8, 0, 0, 0, time.UTC)),
	})

	// 预览：before 只命中 2026-06-01 之前发布的 old
	result, err := f.outbound.CallTool(ctx, "mark_all_read", map[string]any{"before": "2026-06-01T00:00:00Z"})
	require.NoError(t, err)
	payload := decodeResult(t, result)
	require.Equal(t, true, payload["preview"])
	require.Equal(t, 1, intPayload(t, payload["count"]))

	// 执行
	result, err = f.outbound.CallTool(ctx, "mark_all_read", map[string]any{"before": "2026-06-01T00:00:00Z", "confirm": true})
	require.NoError(t, err)
	require.Equal(t, 1, intPayload(t, decodeResult(t, result)["affectedCount"]))

	entries, err := f.entryRepo.List(ctx, repository.EntryListFilter{})
	require.NoError(t, err)
	readByID := map[int64]bool{}
	for _, e := range entries {
		readByID[e.ID] = e.Read
	}
	require.True(t, readByID[old])
	require.False(t, readByID[recent])

	// 非法 before
	_, err = f.outbound.CallTool(ctx, "mark_all_read", map[string]any{"before": "not-a-time"})
	require.Error(t, err)
	require.Contains(t, err.Error(), "RFC3339")
}

func TestOutboundWrite_SummarizeEntry_LocalFallback(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	entryID := testutil.SeedEntry(t, f.db, model.Entry{
		FeedID:  testutil.SeedFeed(t, f.db, model.Feed{Title: "F", URL: "https://example.com/feed"}),
		Title:   stringPtr("标题"),
		Content: stringPtr("<p>正文内容，足够总结一段。</p>"),
	})
	ai := servicemock.NewMockAIService(ctrl)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(nil, nil, nil, ai)

	ai.EXPECT().GetCachedSummary(gomock.Any(), entryID, false).Return(nil, nil)
	ai.EXPECT().Summarize(gomock.Any(), entryID, gomock.Any(), "标题", false).
		Return(nil, nil, errors.New("模型未配置"))
	ai.EXPECT().SummarizeLocal(gomock.Any(), entryID, gomock.Any(), "标题", false).
		Return("本地规则摘要", nil)

	result, err := f.outbound.CallTool(ctx, "summarize_entry", map[string]any{"entryId": strconv.FormatInt(entryID, 10)})
	require.NoError(t, err)
	payload := decodeResult(t, result)
	require.Equal(t, false, payload["cached"])
	require.Equal(t, "本地规则摘要", payload["summary"])
}

func TestOutboundWrite_TranslateEntry_NotConfigured(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	entryID := testutil.SeedEntry(t, f.db, model.Entry{
		FeedID:  testutil.SeedFeed(t, f.db, model.Feed{Title: "F", URL: "https://example.com/feed"}),
		Title:   stringPtr("标题"),
		Content: stringPtr("<p>原文段落。</p>"),
	})
	ai := servicemock.NewMockAIService(ctrl)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(nil, nil, nil, ai)

	ai.EXPECT().GetCachedTranslation(gomock.Any(), entryID, false).Return(nil, nil)
	ai.EXPECT().TranslateBlocks(gomock.Any(), entryID, gomock.Any(), "标题", false).
		Return(nil, nil, nil, errors.New("翻译模型未配置"))

	_, err := f.outbound.CallTool(ctx, "translate_entry", map[string]any{"entryId": strconv.FormatInt(entryID, 10)})
	require.Error(t, err)
	require.Contains(t, err.Error(), "翻译模型未配置")
}

func TestOutboundWrite_CreateRule_ServiceErrorPassthrough(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	filters := servicemock.NewMockFilterService(ctrl)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(nil, nil, filters, nil)

	filters.EXPECT().Create(gomock.Any(), gomock.Any()).Return(model.Filter{}, errors.New("校验失败：动作不合法"))
	_, err := f.outbound.CallTool(ctx, "create_rule", map[string]any{"name": "坏规则"})
	require.Error(t, err)
	require.Contains(t, err.Error(), "动作不合法")
}

func TestOutboundWrite_ListRules_KindView(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	filters := servicemock.NewMockFilterService(ctrl)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(nil, nil, filters, nil)

	rule := model.Filter{ID: 1, Name: "规则", Kind: model.FilterKindRule, Enabled: true, ScopeType: model.FilterScopeAll}
	view := model.Filter{ID: 2, Name: "视图", Kind: model.FilterKindView, Enabled: true, ScopeType: model.FilterScopeView, ScopeView: "picture"}
	filters.EXPECT().List(gomock.Any()).Return([]model.Filter{rule, view}, nil)

	result, err := f.outbound.CallTool(ctx, "list_rules", map[string]any{"kind": "view"})
	require.NoError(t, err)
	payload := decodeResult(t, result)
	require.Equal(t, 1, intPayload(t, payload["count"]))
	rules, ok := payload["rules"].([]any)
	require.True(t, ok)
	require.Len(t, rules, 1)
	first, ok := rules[0].(map[string]any)
	require.True(t, ok)
	require.Equal(t, "view", first["kind"])
}

func TestOutboundWrite_AddFeed_FolderNotFound(t *testing.T) {
	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	clientFactory := network.NewClientFactoryForTest(&http.Client{})
	feedSvc := service.NewFeedService(f.feedRepo, f.folderRepo, f.entryRepo, nil, nil, clientFactory, nil, nil)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(feedSvc, nil, nil, nil)

	_, err := f.outbound.CallTool(ctx, "add_feed", map[string]any{
		"url":      "https://example.com/rss-missing-folder",
		"folderId": "999999",
	})
	require.Error(t, err)
	require.Contains(t, err.Error(), "不存在")
}

// TestOutboundDispatch_BigIntReadOnlyIDs 经真实 Dispatch（tools/call）走大整数 id：
// 2^53 以上的数字不再经 float64 截断，条目/订阅 id 精确解析并回传。
func TestOutboundDispatch_BigIntReadOnlyIDs(t *testing.T) {
	f := newWriteFixture(t)
	ctx := context.Background()

	bigFeed := int64(9007199254740993)
	bigEntry := int64(9007199254740995)
	testutil.SeedFeed(t, f.db, model.Feed{ID: bigFeed, Title: "大整数源", URL: "https://example.com/big"})
	testutil.SeedEntry(t, f.db, model.Entry{
		ID:      bigEntry,
		FeedID:  bigFeed,
		Title:   stringPtr("大整数条目"),
		URL:     stringPtr("https://example.com/big/1"),
		Content: stringPtr("<p>body</p>"),
	})

	// get_entry：数字 id（>2^53）精确命中并原样回传。
	resp, respond := f.outbound.Dispatch(ctx, service.MCPRPCRequest{
		Method: "tools/call",
		Params: json.RawMessage(`{"name":"get_entry","arguments":{"id":9007199254740995}}`),
	})
	require.True(t, respond)
	require.Nil(t, resp.Error)
	payload := decodeResult(t, resp.Result.(mcp.CallToolResult))
	require.Equal(t, "9007199254740995", payload["id"])
	require.Equal(t, "9007199254740993", payload["feedId"])
	require.Equal(t, "大整数条目", payload["title"])

	// get_entry：数字字符串 id 同样精确。
	resp, respond = f.outbound.Dispatch(ctx, service.MCPRPCRequest{
		Method: "tools/call",
		Params: json.RawMessage(`{"name":"get_entry","arguments":{"id":"9007199254740995"}}`),
	})
	require.True(t, respond)
	require.Nil(t, resp.Error)
	payload = decodeResult(t, resp.Result.(mcp.CallToolResult))
	require.Equal(t, "9007199254740995", payload["id"])

	// list_entries：feedId 数字大整数精确过滤，命中该源条目。
	resp, respond = f.outbound.Dispatch(ctx, service.MCPRPCRequest{
		Method: "tools/call",
		Params: json.RawMessage(`{"name":"list_entries","arguments":{"feedId":9007199254740993,"limit":20}}`),
	})
	require.True(t, respond)
	require.Nil(t, resp.Error)
	payload = decodeResult(t, resp.Result.(mcp.CallToolResult))
	require.Equal(t, float64(1), payload["count"])
	entries := payload["entries"].([]any)
	require.Len(t, entries, 1)
	first := entries[0].(map[string]any)
	require.Equal(t, "9007199254740995", first["id"])
	require.Equal(t, "9007199254740993", first["feedId"])
}

// TestOutboundDispatch_CreateRuleBigIntScope 经 Dispatch 建规则：scopeId / scopeIds 里的
// 大整数（数字与数字字符串混排）精确落库到 FilterWriteParams，非法元素仍明确报错。
func TestOutboundDispatch_CreateRuleBigIntScope(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	f := newWriteFixture(t)
	ctx := context.Background()
	f.enableWrite(t, ctx)

	filters := servicemock.NewMockFilterService(ctrl)
	f.outbound = service.NewMCPOutboundService(f.settings, mustEntryService(f), f.feedRepo, f.folderRepo).
		WithWriteDependencies(nil, nil, filters, nil)

	var captured service.FilterWriteParams
	filters.EXPECT().Create(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, p service.FilterWriteParams) (model.Filter, error) {
			captured = p
			return model.Filter{
				ID: 9, Name: p.Name, Kind: model.FilterKindRule, Enabled: true,
				ScopeType: p.ScopeType, ScopeID: p.ScopeID, ScopeIDs: p.ScopeIDs,
			}, nil
		},
	)

	resp, respond := f.outbound.Dispatch(ctx, service.MCPRPCRequest{
		Method: "tools/call",
		Params: json.RawMessage(`{"name":"create_rule","arguments":{"name":"大整数规则","scopeType":"feed","scopeId":9007199254740995,"scopeIds":[9007199254740993,"9007199254740995",9007199254740994]}}`),
	})
	require.True(t, respond)
	require.Nil(t, resp.Error)
	require.NotNil(t, captured.ScopeID)
	require.Equal(t, int64(9007199254740995), *captured.ScopeID)
	require.Equal(t, []int64{9007199254740993, 9007199254740995, 9007199254740994}, captured.ScopeIDs)

	// 非法元素（非数字字符串）经 Dispatch 明确报错，不落 service。
	filters.EXPECT().Create(gomock.Any(), gomock.Any()).Times(0)
	resp, respond = f.outbound.Dispatch(ctx, service.MCPRPCRequest{
		Method: "tools/call",
		Params: json.RawMessage(`{"name":"create_rule","arguments":{"name":"坏规则","scopeIds":["abc"]}}`),
	})
	require.True(t, respond)
	require.NotNil(t, resp.Error)
	require.Contains(t, resp.Error.Message, "scopeIds")
}
