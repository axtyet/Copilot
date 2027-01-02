package service_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"sync"
	"testing"
	"time"

	"go.uber.org/mock/gomock"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"github.com/stretchr/testify/require"

	"krss/backend/internal/hashutil"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
	servicemock "krss/backend/internal/service/mock"
	"krss/backend/pkg/network"
)

const (
	syncTestPluginID   = "miniflux-test"
	syncTestProviderID = "default"
	syncProviderKey    = "plugin.provider.sync.source"
)

// fakeSyncPlugin 只实现同步源用到的两个可选口：能力派发与权限判断。
// 其余 PluginService 方法通过内嵌 nil 接口占位，测试不会调用到。
type fakeSyncPlugin struct {
	service.PluginService
	mu       sync.Mutex
	requests []plugin.SyncRequest
	handler  func(ctx context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error)
	granted  map[string]bool
	catalog  []plugin.CatalogItem
	settings map[string]map[string]string
}

func (f *fakeSyncPlugin) InvokeCapability(ctx context.Context, pluginID, key string, payload json.RawMessage) (plugin.CapabilityResult, error) {
	var req plugin.SyncRequest
	if err := json.Unmarshal(payload, &req); err != nil {
		return plugin.CapabilityResult{}, err
	}
	f.mu.Lock()
	f.requests = append(f.requests, req)
	h := f.handler
	f.mu.Unlock()
	if key != plugin.CapabilityKeySyncSource {
		return plugin.CapabilityResult{}, errors.New("unexpected capability key: " + key)
	}
	resp, err := h(ctx, req)
	if err != nil {
		return plugin.CapabilityResult{}, err
	}
	raw, err := json.Marshal(resp)
	if err != nil {
		return plugin.CapabilityResult{}, err
	}
	return plugin.CapabilityResult{Payload: raw}, nil
}

func (f *fakeSyncPlugin) PermissionGranted(_ context.Context, _ string, perm string) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.granted == nil {
		return true
	}
	return f.granted[perm]
}

func (f *fakeSyncPlugin) setHandler(h func(ctx context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error)) {
	f.mu.Lock()
	f.handler = h
	f.mu.Unlock()
}

// Catalog / PluginSetting 供同步源订阅写网关测试（新增订阅路由策略）。
func (f *fakeSyncPlugin) Catalog(_ context.Context) ([]plugin.CatalogItem, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.catalog, nil
}

func (f *fakeSyncPlugin) PluginSetting(_ context.Context, pluginID, key string) (string, bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.settings == nil {
		return "", false
	}
	v, ok := f.settings[pluginID][key]
	return v, ok
}

func (f *fakeSyncPlugin) setCatalog(items []plugin.CatalogItem, settings map[string]map[string]string) {
	f.mu.Lock()
	f.catalog = items
	f.settings = settings
	f.mu.Unlock()
}

type syncTestEnv struct {
	db       *sql.DB
	syncRepo repository.PluginSyncRepository
	feeds    repository.FeedRepository
	folders  repository.FolderRepository
	entries  repository.EntryRepository
	settings repository.SettingsRepository
	plugin   *fakeSyncPlugin
	svc      service.SyncSourceService
}

func newSyncTestEnv(t *testing.T, filterSvc service.FilterService, opts ...service.SyncSourceOption) *syncTestEnv {
	t.Helper()
	return newSyncTestEnvReg(t, nil, filterSvc, opts...)
}

// newSyncTestEnvReg 注入真实注册表（用于校验插件启用位/授权/能力登记的网关分支）。
func newSyncTestEnvReg(t *testing.T, reg *plugin.Registry, filterSvc service.FilterService, opts ...service.SyncSourceOption) *syncTestEnv {
	t.Helper()
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	feeds := repository.NewFeedRepository(db)
	folders := repository.NewFolderRepository(db)
	entries := repository.NewEntryRepository(db)
	settings := repository.NewSettingsRepository(db)
	require.NoError(t, settings.Set(ctx, syncProviderKey, `{"kind":"sync.source","pluginId":"`+syncTestPluginID+`","id":"`+syncTestProviderID+`"}`))
	fake := &fakeSyncPlugin{}
	refresh := service.NewRefreshService(feeds, entries, nil, nil, network.NewClientFactoryForTest(&http.Client{}), nil, nil, filterSvc)
	deps := service.SyncSourceDeps{
		Plugins:   fake,
		Providers: nil,
		Registry:  reg,
		Settings:  settings,
		Sync:      repository.NewPluginSyncRepository(db),
		Feeds:     feeds,
		Folders:   folders,
		Entries:   entries,
		Refresh:   refresh,
	}
	allOpts := append([]service.SyncSourceOption{
		service.WithSyncSourceAutoCooldown(0),
		service.WithSyncSourceFlushDebounce(time.Hour),
	}, opts...)
	svc := service.NewSyncSourceService(deps, allOpts...)
	return &syncTestEnv{
		db:       db,
		syncRepo: repository.NewPluginSyncRepository(db),
		feeds:    feeds,
		folders:  folders,
		entries:  entries,
		settings: settings,
		plugin:   fake,
		svc:      svc,
	}
}

func syncResp(pull plugin.SyncPullResult) plugin.SyncResponse {
	return plugin.SyncResponse{Op: plugin.SyncOpPull, Pull: &pull}
}

func shaHex(s string) string { return hashutil.SHA256Hex(s) }

// seedSyncFeed 种一条带 source_type 的订阅（testutil.SeedFeed 不写 source_type 列）。
func seedSyncFeed(t *testing.T, db *sql.DB, feed model.Feed) int64 {
	t.Helper()
	id := testutil.SeedFeed(t, db, feed)
	if feed.SourceType != "" {
		_, err := db.ExecContext(context.Background(), `UPDATE feeds SET source_type = ? WHERE id = ?`, feed.SourceType, id)
		require.NoError(t, err)
	}
	return id
}

func TestSyncSource_PullMultiPage_CursorPersistedOnlyWhenDone(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()

	feed := plugin.SyncFeed{Key: "f1", URL: "https://example.com/feed.xml", Title: "Feed One", Folder: "Tech"}
	entries := []plugin.SyncEntry{
		{Key: "e1", FeedKey: "f1", URL: "https://example.com/1", Title: "One", Content: "body1"},
	}
	phase := 1
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		require.Equal(t, plugin.SyncOpPull, req.Op)
		switch req.Cursor {
		case "":
			return syncResp(plugin.SyncPullResult{
				NextCursor:   "c1",
				Done:         false,
				ReplaceFeeds: true,
				Feeds:        []plugin.SyncFeed{feed},
				Entries:      entries,
			}), nil
		case "c1":
			if phase == 1 {
				return plugin.SyncResponse{}, errors.New("boom")
			}
			return syncResp(plugin.SyncPullResult{
				NextCursor: "c2",
				Done:       true,
				Entries: []plugin.SyncEntry{
					{Key: "e1", FeedKey: "f1", URL: "https://example.com/1", Title: "One", Content: "body1"},
					{Key: "e2", FeedKey: "f1", URL: "https://example.com/2", Title: "Two", Content: "body2"},
				},
			}), nil
		default:
			return plugin.SyncResponse{}, errors.New("unexpected cursor " + req.Cursor)
		}
	})

	// 第一轮：第二页失败 —— 游标必须不推进（仍是空），错误落库；已入库条目与订阅保留。
	_, err := env.svc.SyncIfConfigured(ctx)
	require.Error(t, err)
	require.Contains(t, err.Error(), "boom")
	state, err := env.syncRepo.GetState(ctx, syncTestPluginID)
	require.NoError(t, err)
	require.Equal(t, "", state.Cursor, "尚未 Done，游标不得持久化")
	require.Contains(t, state.LastError, "boom")
	require.NotEmpty(t, state.LastAttemptAt)

	// 文件夹按名自动创建、订阅落成 plugin 源。
	folder, err := env.folders.FindByName(ctx, "Tech", nil)
	require.NoError(t, err)
	require.NotNil(t, folder)
	listed, err := env.feeds.List(ctx, &folder.ID)
	require.NoError(t, err)
	require.Len(t, listed, 1)
	require.Equal(t, model.FeedSourcePlugin, listed[0].SourceType)
	require.Equal(t, "https://example.com/feed.xml", listed[0].URL)
	feedID := listed[0].ID
	require.Equal(t, 1, countEntries(t, env.entries, feedID))

	// 第二轮重跑（从空游标开始）：成功 Done 才落游标 c2，e1 不重复入库，e2 新增。
	phase = 2
	summary, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	require.True(t, summary.Ran)
	require.Equal(t, 1, summary.New[feedID])
	require.Equal(t, 0, summary.Updated[feedID])
	state, err = env.syncRepo.GetState(ctx, syncTestPluginID)
	require.NoError(t, err)
	require.Equal(t, "c2", state.Cursor)
	require.Empty(t, state.LastError)
	require.NotEmpty(t, state.LastSyncAt)
	require.Equal(t, 2, countEntries(t, env.entries, feedID), "重跑 e1 幂等不重复")

	// 映射齐全。
	link1, err := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "e1")
	require.NoError(t, err)
	require.NotNil(t, link1)
	link2, err := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "e2")
	require.NoError(t, err)
	require.NotNil(t, link2)
	require.Equal(t, feedID, link2.FeedID)
}

func countEntries(t *testing.T, entries repository.EntryRepository, feedID int64) int {
	t.Helper()
	list, err := entries.List(context.Background(), repository.EntryListFilter{FeedID: &feedID, IncludeMuted: true, IncludeFolded: true})
	require.NoError(t, err)
	return len(list)
}

func (e *syncTestEnv) seedManagedFeed(t *testing.T) int64 {
	t.Helper()
	feed, err := e.feeds.Create(context.Background(), model.Feed{
		Title:      "Managed",
		URL:        "https://example.com/managed",
		SourceType: model.FeedSourcePlugin,
	})
	require.NoError(t, err)
	return feed.ID
}

func TestSyncSource_PullContractViolation_CursorNotAdvanced(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: req.Cursor, Done: false}), nil
	})
	_, err := env.svc.SyncIfConfigured(ctx)
	require.Error(t, err)
	require.Contains(t, err.Error(), "游标未推进")
}

func TestSyncSource_ReconcileFeeds_CreateUpdateAdoptConflictDelete(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()

	// 预置：RSS 订阅（可被同 URL 接管）、MCP 订阅（非 RSS，冲突跳过）、其它插件的同步源订阅。
	adoptID := seedSyncFeed(t, env.db, model.Feed{Title: "Old RSS", URL: "https://example.com/adopt.xml", SourceType: model.FeedSourceRSS})
	mcpID := seedSyncFeed(t, env.db, model.Feed{Title: "MCP", URL: "https://example.com/mcp.xml", SourceType: model.FeedSourceMCP})
	otherID := seedSyncFeed(t, env.db, model.Feed{Title: "Other", URL: "https://example.com/other.xml", SourceType: model.FeedSourcePlugin})
	existingFolderID := testutil.SeedFolder(t, env.db, "Existing", nil, "article")
	managedID := seedSyncFeed(t, env.db, model.Feed{Title: "Managed", URL: "https://example.com/gone.xml", SourceType: model.FeedSourcePlugin})
	require.NoError(t, env.syncRepo.UpsertFeedLink(ctx, "other-plugin", "other-key", otherID, "2026-01-01T00:00:00Z"))
	require.NoError(t, env.syncRepo.UpsertFeedLink(ctx, syncTestPluginID, "stale", managedID, "2026-01-01T00:00:00Z"))

	remote := []plugin.SyncFeed{
		{Key: "adopt", URL: "https://example.com/adopt.xml", Title: "Adopted Title", Folder: "Existing"},
		{Key: "conflict-mcp", URL: "https://example.com/mcp.xml", Title: "MCP Remote"},
		{Key: "conflict-other", URL: "https://example.com/other.xml", Title: "Other Remote"},
		{Key: "fresh", URL: "https://example.com/fresh.xml", Title: "Fresh", Folder: "NewFolder"},
	}
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c1", Done: true, ReplaceFeeds: true, Feeds: remote}), nil
	})
	_, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)

	// 接管 RSS：保留 ID 与旧条目、改 source_type，写映射。
	adopted, err := env.feeds.GetByID(ctx, adoptID)
	require.NoError(t, err)
	require.Equal(t, model.FeedSourcePlugin, adopted.SourceType)
	require.Equal(t, "Adopted Title", adopted.Title)
	require.Equal(t, existingFolderID, *adopted.FolderID)
	link, err := env.syncRepo.GetFeedLink(ctx, syncTestPluginID, "adopt")
	require.NoError(t, err)
	require.Equal(t, adoptID, link.FeedID)

	// MCP/其它插件订阅冲突：不接管、不改动、不写映射；warning 记录。
	mcpFeed, err := env.feeds.GetByID(ctx, mcpID)
	require.NoError(t, err)
	require.Equal(t, model.FeedSourceMCP, mcpFeed.SourceType)
	require.Equal(t, "MCP", mcpFeed.Title)
	otherFeed, err := env.feeds.GetByID(ctx, otherID)
	require.NoError(t, err)
	require.Equal(t, "Other", otherFeed.Title)
	state, err := env.syncRepo.GetState(ctx, syncTestPluginID)
	require.NoError(t, err)
	require.Contains(t, state.LastWarning, "冲突")
	conflictLink, err := env.syncRepo.GetFeedLink(ctx, syncTestPluginID, "conflict-mcp")
	require.NoError(t, err)
	require.Nil(t, conflictLink)

	// 新建 fresh + 新文件夹。
	newFolder, err := env.folders.FindByName(ctx, "NewFolder", nil)
	require.NoError(t, err)
	require.NotNil(t, newFolder)
	fresh, err := env.feeds.FindByURL(ctx, "https://example.com/fresh.xml")
	require.NoError(t, err)
	require.NotNil(t, fresh)
	require.Equal(t, model.FeedSourcePlugin, fresh.SourceType)
	require.Equal(t, newFolder.ID, *fresh.FolderID)

	// 远端已移除的 stale 订阅被删除，映射清理。
	_, err = env.feeds.GetByID(ctx, managedID)
	require.Error(t, err)
	staleLink, err := env.syncRepo.GetFeedLink(ctx, syncTestPluginID, "stale")
	require.NoError(t, err)
	require.Nil(t, staleLink)

	// 空数组 ReplaceFeeds：本轮托管订阅全部删除（空数组即远端没有订阅），非托管保留。
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c2", Done: true, ReplaceFeeds: true, Feeds: []plugin.SyncFeed{}}), nil
	})
	_, err = env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	_, err = env.feeds.GetByID(ctx, adoptID)
	require.Error(t, err)
	_, err = env.feeds.GetByID(ctx, fresh.ID)
	require.Error(t, err)
	links, err := env.syncRepo.ListFeedLinks(ctx, syncTestPluginID)
	require.NoError(t, err)
	require.Empty(t, links)
	// 冲突未接管的两个普通订阅仍在。
	_, err = env.feeds.GetByID(ctx, mcpID)
	require.NoError(t, err)
	_, err = env.feeds.GetByID(ctx, otherID)
	require.NoError(t, err)
}

func TestSyncSource_ReconcileFeeds_UpdateFields(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()
	feed := plugin.SyncFeed{Key: "f1", URL: "https://example.com/feed.xml", Title: "V1", Fields: map[string]string{"custom_field": "v"}}
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c1", Done: true, ReplaceFeeds: true, Feeds: []plugin.SyncFeed{feed}}), nil
	})
	_, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	created, err := env.feeds.FindByURL(ctx, "https://example.com/feed.xml")
	require.NoError(t, err)
	require.Equal(t, "V1", created.Title)
	require.Equal(t, model.FeedSourcePlugin, created.SourceType)
	require.Equal(t, map[string]string{"custom_field": "v"}, created.SyncFields)

	// URL 变更撞到另一条本地订阅的 UNIQUE：跳过该订阅并记 warning，不覆盖别的订阅。
	conflictID := seedSyncFeed(t, env.db, model.Feed{Title: "Occupied", URL: "https://example.com/occupied.xml", SourceType: model.FeedSourceRSS})
	feed.Title = "V2"
	feed.URL = "https://example.com/occupied.xml"
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c2", Done: true, ReplaceFeeds: true, Feeds: []plugin.SyncFeed{feed}}), nil
	})
	_, err = env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	unchanged, err := env.feeds.GetByID(ctx, created.ID)
	require.NoError(t, err)
	require.Equal(t, "V1", unchanged.Title)
	require.Equal(t, "https://example.com/feed.xml", unchanged.URL)
	require.Equal(t, map[string]string{"custom_field": "v"}, unchanged.SyncFields)
	occupied, err := env.feeds.GetByID(ctx, conflictID)
	require.NoError(t, err)
	require.Equal(t, model.FeedSourceRSS, occupied.SourceType)

	// 正常更新标题/URL；远端把额外字段清空（非 nil 空值 map），本地跟随清空。
	newURL := "https://example.com/feed-v2.xml"
	feed.URL = newURL
	feed.Fields = map[string]string{"custom_field": ""}
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c3", Done: true, ReplaceFeeds: true, Feeds: []plugin.SyncFeed{feed}}), nil
	})
	_, err = env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	updated, err := env.feeds.GetByID(ctx, created.ID)
	require.NoError(t, err)
	require.Equal(t, "V2", updated.Title)
	require.Equal(t, newURL, updated.URL)
	require.Equal(t, map[string]string{"custom_field": ""}, updated.SyncFields)
}

func TestSyncSource_IngestEntries_AdoptTombstonePipelineAndRemoteState(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	filterSvc := servicemock.NewMockFilterService(ctrl)
	env := newSyncTestEnv(t, filterSvc)
	ctx := context.Background()

	// 首轮只建订阅。
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c1", Done: true, ReplaceFeeds: true, Feeds: []plugin.SyncFeed{
			{Key: "f1", URL: "https://example.com/feed.xml", Title: "Feed"},
		}}), nil
	})
	_, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	feed, err := env.feeds.FindByURL(ctx, "https://example.com/feed.xml")
	require.NoError(t, err)

	// 预置：
	// e1 已存在（hash 收养，内容相同）；
	// e4 按 URL 收养（旧 hash 不匹配，URL 相同）。
	oneTitle, oneBody := "One", "body1"
	adoptHashID := testutil.SeedEntry(t, env.db, model.Entry{FeedID: feed.ID, Hash: shaHex("e1"), Title: &oneTitle, URL: syncStrPtr("https://example.com/1"), Content: &oneBody})
	fourTitle := "Four"
	urlAdoptID := testutil.SeedEntry(t, env.db, model.Entry{FeedID: feed.ID, Hash: "legacy-hash", Title: &fourTitle, URL: syncStrPtr("https://example.com/4"), Content: syncStrPtr("body4")})
	// e3 已被清理过：墓碑命中不得回流。
	_, err = env.db.ExecContext(ctx, `INSERT INTO entry_tombstones (feed_id, hash, url, created_at) VALUES (?, ?, ?, ?)`, feed.ID, shaHex("e3"), "https://example.com/3", time.Now().UTC().Format(time.RFC3339))
	require.NoError(t, err)

	// 用户对 e1 有 pending outbox（unread）：远端 read=true 不得覆盖本地，也不得回声清掉 outbox。
	// EnqueueOutbox 要求条目已映射到同步源，先写映射（后续同步会复用同一映射）。
	require.NoError(t, env.syncRepo.UpsertEntryLink(ctx, syncTestPluginID, "e1", adoptHashID, feed.ID, false, false, time.Now().UTC().Format(time.RFC3339)))
	ok, err := env.syncRepo.EnqueueOutbox(ctx, syncTestPluginID, adoptHashID, plugin.SyncActionUnread, time.Now().UTC().Format(time.RFC3339))
	require.NoError(t, err)
	require.True(t, ok)

	// 规则/质量后处理只应拿到本次真正新增的条目（e2），更新/收养/墓碑都不算。
	var filtered []model.Entry
	filterSvc.EXPECT().ApplyToEntries(gomock.Any(), gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, _ model.Feed, entries []model.Entry) (int, error) {
			filtered = append(filtered, entries...)
			return 0, nil
		},
	).Times(1)

	remoteEntries := []plugin.SyncEntry{
		{Key: "e1", FeedKey: "f1", URL: "https://example.com/1", Title: "One", Content: "body1", Read: true, Starred: true},
		{Key: "e2", FeedKey: "f1", URL: "https://example.com/2", Title: "Two", Content: "body2", Read: true},
		{Key: "e3", FeedKey: "f1", URL: "https://example.com/3", Title: "Three", Content: "body3"},
		{Key: "e4", FeedKey: "f1", URL: "https://example.com/4", Title: "Four", Content: "body4", Starred: true},
		{Key: "bad-no-url", FeedKey: "f1", Title: "No URL"},
		{Key: "orphan-feed", FeedKey: "missing", URL: "https://example.com/x"},
	}
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c2", Done: true, Entries: remoteEntries}), nil
	})
	summary, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	require.Equal(t, 1, summary.New[feed.ID], "仅 e2 为新增")
	require.Equal(t, 0, summary.Updated[feed.ID])
	require.Len(t, filtered, 1, "过滤规则只作用于新增条目")
	twoTitle := "Two"
	require.Equal(t, &twoTitle, filtered[0].Title)

	// hash 收养：e1 映射到既有条目，本地 read/starred 不被远端覆盖（pending outbox），outbox 仍在。
	link1, err := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "e1")
	require.NoError(t, err)
	require.NotNil(t, link1)
	require.Equal(t, adoptHashID, link1.EntryID)
	e1, err := env.entries.GetByID(ctx, adoptHashID)
	require.NoError(t, err)
	require.False(t, e1.Read)
	require.False(t, e1.Starred)
	pending, err := env.syncRepo.PendingOutboxEntryIDs(ctx, syncTestPluginID, []int64{adoptHashID})
	require.NoError(t, err)
	require.True(t, pending[adoptHashID])

	// URL 收养：e4 复用既有条目 ID，不新建同 URL 条目。
	link4, err := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "e4")
	require.NoError(t, err)
	require.NotNil(t, link4)
	require.Equal(t, urlAdoptID, link4.EntryID)
	all, err := env.entries.List(ctx, repository.EntryListFilter{FeedID: &feed.ID, IncludeMuted: true, IncludeFolded: true})
	require.NoError(t, err)
	urlCount := 0
	for _, e := range all {
		if e.URL != nil && *e.URL == "https://example.com/4" {
			urlCount++
		}
	}
	require.Equal(t, 1, urlCount)

	// e2 新增：远端 read=true 应用。
	link2, err := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "e2")
	require.NoError(t, err)
	require.NotNil(t, link2)
	e2, err := env.entries.GetByID(ctx, link2.EntryID)
	require.NoError(t, err)
	require.True(t, e2.Read)

	// e3 墓碑命中：不入库、不建映射。
	link3, err := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "e3")
	require.NoError(t, err)
	require.Nil(t, link3)
	for _, e := range all {
		require.False(t, e.Hash == shaHex("e3"))
	}

	// 非法条目被跳过并记 warning。
	state, err := env.syncRepo.GetState(ctx, syncTestPluginID)
	require.NoError(t, err)
	require.Contains(t, state.LastWarning, "缺少 url")
	require.Contains(t, state.LastWarning, "未知远端订阅")
}

func syncStrPtr(s string) *string { return &s }

func TestSyncSource_RemoteReadNotAppliedWhenLocalPending(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c1", Done: true, ReplaceFeeds: true, Feeds: []plugin.SyncFeed{
			{Key: "f1", URL: "https://example.com/feed.xml", Title: "Feed"},
		}}), nil
	})
	_, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)

	// 首轮无 pending：远端 read=true 生效。
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c2", Done: true, Entries: []plugin.SyncEntry{
			{Key: "e1", FeedKey: "f1", URL: "https://example.com/1", Title: "One", Read: true, Starred: true},
		}}), nil
	})
	_, err = env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	link, err := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "e1")
	require.NoError(t, err)
	entry, err := env.entries.GetByID(ctx, link.EntryID)
	require.NoError(t, err)
	require.True(t, entry.Read)
	require.True(t, entry.Starred)

	// 本地置未读 + 入队 unread；远端又报 read=true —— 有 pending outbox，跳过不回声。
	require.NoError(t, env.entries.UpdateReadStatus(ctx, entry.ID, false))
	_, err = env.syncRepo.EnqueueOutbox(ctx, syncTestPluginID, entry.ID, plugin.SyncActionUnread, time.Now().UTC().Format(time.RFC3339))
	require.NoError(t, err)
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c3", Done: true, Entries: []plugin.SyncEntry{
			{Key: "e1", FeedKey: "f1", URL: "https://example.com/1", Title: "One", Read: true, Starred: false},
		}}), nil
	})
	_, err = env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	entry, err = env.entries.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	require.False(t, entry.Read, "pending outbox 时远端 read 不得覆盖本地")
	require.True(t, entry.Starred, "pending 时远端 starred 同样跳过")
	remaining, err := env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Len(t, remaining, 1)
	require.Equal(t, plugin.SyncActionUnread, remaining[0].Action)
}

func TestSyncSource_Outbox_UserActionsDedupeLatestPartialAcceptFailure(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c1", Done: true, ReplaceFeeds: true, Feeds: []plugin.SyncFeed{
			{Key: "f1", URL: "https://example.com/feed.xml", Title: "Feed"},
		}}), nil
	})
	_, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	feed, err := env.feeds.FindByURL(ctx, "https://example.com/feed.xml")
	require.NoError(t, err)

	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c2", Done: true, Entries: []plugin.SyncEntry{
			{Key: "e1", FeedKey: "f1", URL: "https://example.com/1", Title: "One"},
			{Key: "e2", FeedKey: "f1", URL: "https://example.com/2", Title: "Two"},
		}}), nil
	})
	_, err = env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	link1, err := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "e1")
	require.NoError(t, err)
	link2, err := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "e2")
	require.NoError(t, err)

	entrySvc := service.NewEntryService(env.entries, env.feeds, env.folders, nil).WithSyncSourceOutbox(env.svc)

	// 同一维度连续改状态：入队去重，以最新动作为准（status 内 last-wins）。
	require.NoError(t, entrySvc.MarkAsRead(ctx, link1.EntryID, true))
	require.NoError(t, entrySvc.MarkAsRead(ctx, link1.EntryID, false))
	items, err := env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Len(t, items, 1)
	require.Equal(t, plugin.SyncActionUnread, items[0].Action)
	require.Equal(t, repository.OutboxKindStatus, items[0].Kind)

	// 批量已读 + 星标：两个维度独立排队，互不覆盖（e2 同时有 status/read 与 star/star）。
	require.NoError(t, entrySvc.MarkManyAsRead(ctx, []int64{link1.EntryID, link2.EntryID}, true))
	require.NoError(t, entrySvc.MarkAsStarred(ctx, link2.EntryID, true))
	items, err = env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Len(t, items, 3)
	byKey := map[syncOutboxKey]repository.PluginSyncOutboxItem{}
	for _, it := range items {
		byKey[syncOutboxKey{key: it.RemoteEntryKey, action: it.Action}] = it
	}
	require.Equal(t, repository.OutboxKindStatus, byKey[syncOutboxKey{"e1", plugin.SyncActionRead}].Kind)
	require.Equal(t, repository.OutboxKindStatus, byKey[syncOutboxKey{"e2", plugin.SyncActionRead}].Kind)
	require.Equal(t, repository.OutboxKindStar, byKey[syncOutboxKey{"e2", plugin.SyncActionStar}].Kind)

	// 全部已读：按筛选口径批量入队 read，只更新 status 维度，不覆盖 e2 的 star 行。
	require.NoError(t, env.entries.UpdateReadStatus(ctx, link1.EntryID, false))
	require.NoError(t, env.entries.UpdateReadStatus(ctx, link2.EntryID, false))
	feedID := feed.ID
	require.NoError(t, entrySvc.MarkAllAsRead(ctx, &feedID, nil, nil))
	items, err = env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Len(t, items, 3)
	byKey = map[syncOutboxKey]repository.PluginSyncOutboxItem{}
	for _, it := range items {
		byKey[syncOutboxKey{key: it.RemoteEntryKey, action: it.Action}] = it
	}
	require.Equal(t, plugin.SyncActionRead, byKey[syncOutboxKey{"e1", plugin.SyncActionRead}].Action)
	require.Equal(t, plugin.SyncActionRead, byKey[syncOutboxKey{"e2", plugin.SyncActionRead}].Action)
	require.Equal(t, repository.OutboxKindStar, byKey[syncOutboxKey{"e2", plugin.SyncActionStar}].Kind)

	// push 部分接受：e1 read 与 e2 star 接受删除；e2 read 失败保留并记录失败。
	// 第一轮带走三条；因有成功删除，本批会再拉剩余 e2 read 推一轮（仍失败则停手）。
	pushRound := 0
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		require.Equal(t, plugin.SyncOpPush, req.Op)
		pushRound++
		if pushRound == 1 {
			require.Len(t, req.Changes, 3)
			return plugin.SyncResponse{Op: plugin.SyncOpPush, Push: &plugin.SyncPushResult{
				Accepted: []plugin.SyncChange{
					{EntryKey: "e1", Action: plugin.SyncActionRead},
					{EntryKey: "e2", Action: plugin.SyncActionStar},
				},
				Failed: []plugin.SyncPushFailure{{EntryKey: "e2", Action: plugin.SyncActionRead, Error: "nope", Retryable: false}},
			}}, nil
		}
		require.Len(t, req.Changes, 1)
		require.Equal(t, "e2", req.Changes[0].EntryKey)
		require.Equal(t, plugin.SyncActionRead, req.Changes[0].Action)
		return plugin.SyncResponse{Op: plugin.SyncOpPush, Push: &plugin.SyncPushResult{
			Failed: []plugin.SyncPushFailure{{EntryKey: "e2", Action: plugin.SyncActionRead, Error: "again", Retryable: false}},
		}}, nil
	})
	require.NoError(t, env.svc.FlushOutbox(ctx, syncTestPluginID))
	items, err = env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Len(t, items, 1)
	require.Equal(t, "e2", items[0].RemoteEntryKey)
	require.Equal(t, plugin.SyncActionRead, items[0].Action)
	require.Equal(t, "e2: again", items[0].LastError)
	require.Equal(t, 2, items[0].Attempts)

	// 调用失败：行保留，attempts 累加。
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return plugin.SyncResponse{}, errors.New("network down")
	})
	err = env.svc.FlushOutbox(ctx, syncTestPluginID)
	require.Error(t, err)
	items, err = env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Len(t, items, 1)
	require.Equal(t, 3, items[0].Attempts)
	require.Contains(t, items[0].LastError, "network down")

	// 再推成功：清空。
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return plugin.SyncResponse{Op: plugin.SyncOpPush, Push: &plugin.SyncPushResult{
			Accepted: []plugin.SyncChange{{EntryKey: "e2", Action: plugin.SyncActionRead}},
		}}, nil
	})
	require.NoError(t, env.svc.FlushOutbox(ctx, syncTestPluginID))
	items, err = env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Empty(t, items)
}

// syncOutboxKey outbox 测试里的 (远端 key, action) 复合键。
type syncOutboxKey struct {
	key    string
	action string
}

func TestSyncSource_ManagedFeedProtection(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()
	folderID := testutil.SeedFolder(t, env.db, "Managed Folder", nil, "article")
	childID := testutil.SeedFolder(t, env.db, "Child", &folderID, "article")
	managedID := seedSyncFeed(t, env.db, model.Feed{Title: "Managed", URL: "https://example.com/managed.xml", SourceType: model.FeedSourcePlugin, FolderID: &childID})
	normalID := seedSyncFeed(t, env.db, model.Feed{Title: "Normal", URL: "https://example.com/normal.xml", SourceType: model.FeedSourceRSS})

	feedSvc := service.NewFeedService(env.feeds, env.folders, env.entries, nil, nil, nil, nil, nil)
	folderSvc := service.NewFolderService(env.folders, env.feeds)

	// 文件夹子树里有托管订阅：整棵拒绝（父与子都在）。
	require.ErrorIs(t, folderSvc.Delete(ctx, folderID), service.ErrPluginFeedManaged)
	require.ErrorIs(t, folderSvc.Delete(ctx, childID), service.ErrPluginFeedManaged)

	// 单条/批量删除、改地址均改由同步源网关先远端后本地处理；本环境未接网关，
	// 不做托管只读拦截（生产环境网关已接线，远端失败会保留本地订阅）。
	require.NoError(t, feedSvc.Delete(ctx, managedID))
	_, err := env.feeds.GetByID(ctx, managedID)
	require.ErrorIs(t, err, sql.ErrNoRows)

	// 普通订阅不受保护逻辑影响。
	require.NoError(t, feedSvc.Delete(ctx, normalID))
}

func TestSyncSource_StatusAndTrigger(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()

	// 未配置。
	require.NoError(t, env.settings.Delete(ctx, syncProviderKey))
	st, err := env.svc.Status(ctx)
	require.NoError(t, err)
	require.False(t, st.Configured)
	require.False(t, st.Enabled)
	require.Contains(t, st.Reason, "未配置")
	started, err := env.svc.TriggerSync(ctx)
	require.ErrorIs(t, err, service.ErrSyncSourceNotConfigured)
	require.False(t, started)

	// 已配置但未授权。
	require.NoError(t, env.settings.Set(ctx, syncProviderKey, `{"kind":"sync.source","pluginId":"`+syncTestPluginID+`","id":"`+syncTestProviderID+`"}`))
	env.plugin.granted = map[string]bool{}
	st, err = env.svc.Status(ctx)
	require.NoError(t, err)
	require.True(t, st.Configured)
	require.False(t, st.Enabled)
	require.Contains(t, st.Reason, "授权")
	_, err = env.svc.TriggerSync(ctx)
	require.ErrorIs(t, err, service.ErrSyncSourceNotAuthorized)

	// 已授权：可用，状态带最近同步/待回写。
	env.plugin.granted = map[string]bool{plugin.PermissionSyncSource: true}
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c1", Done: true}), nil
	})
	st, err = env.svc.Status(ctx)
	require.NoError(t, err)
	require.True(t, st.Enabled)
	_, err = env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	st, err = env.svc.Status(ctx)
	require.NoError(t, err)
	require.True(t, st.Configured)
	require.True(t, st.Enabled)
	require.NotEmpty(t, st.LastSyncAt)
	require.NotEmpty(t, st.LastAttemptAt)
	require.Equal(t, 0, st.PendingChanges)
}

func TestSyncSource_PostPullFlushRunsWhileSyncFlagHeld(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()

	// 首轮建订阅与条目。
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c1", Done: true, ReplaceFeeds: true, Feeds: []plugin.SyncFeed{
			{Key: "f1", URL: "https://example.com/feed.xml", Title: "Feed"},
		}, Entries: []plugin.SyncEntry{
			{Key: "e1", FeedKey: "f1", URL: "https://example.com/1", Title: "One"},
		}}), nil
	})
	_, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	link, err := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "e1")
	require.NoError(t, err)
	require.NotNil(t, link)

	// 入队一条待回写；去抖设成 1h，如果 runSync 收尾不主动 push，这里不会发生推送。
	ok, err := env.syncRepo.EnqueueOutbox(ctx, syncTestPluginID, link.EntryID, plugin.SyncActionRead, time.Now().UTC().Format(time.RFC3339))
	require.NoError(t, err)
	require.True(t, ok)

	pushCalls := 0
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		switch req.Op {
		case plugin.SyncOpPull:
			return syncResp(plugin.SyncPullResult{NextCursor: "c2", Done: true}), nil
		case plugin.SyncOpPush:
			pushCalls++
			return plugin.SyncResponse{Op: plugin.SyncOpPush, Push: &plugin.SyncPushResult{Accepted: req.Changes}}, nil
		default:
			return plugin.SyncResponse{}, errors.New("unexpected op")
		}
	})

	_, err = env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	require.Equal(t, 1, pushCalls, "pull Done 后必须立即推一轮 outbox（即使单飞标志仍在）")
	items, err := env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Empty(t, items)
}

type fakeRegistrySyncPlugin struct {
	id           string
	label        string
	capability   bool
	withProvider bool
	metadataSync bool
}

func (p fakeRegistrySyncPlugin) Meta() plugin.Meta {
	meta := plugin.Meta{
		ID:          p.id,
		Name:        p.label,
		Version:     "0.1.0",
		Permissions: []string{plugin.PermissionSyncSource},
	}
	if p.metadataSync {
		meta.Sync = &plugin.SyncCapabilities{MetadataSync: true}
	}
	return meta
}
func (fakeRegistrySyncPlugin) Actions() []plugin.Action                   { return nil }
func (fakeRegistrySyncPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (fakeRegistrySyncPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (fakeRegistrySyncPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (p fakeRegistrySyncPlugin) Providers() []plugin.ProviderDescriptor {
	if !p.withProvider {
		return nil
	}
	return []plugin.ProviderDescriptor{{Kind: service.SyncSourceProviderKind, ID: "default", Label: p.label}}
}
func (p fakeRegistrySyncPlugin) CapabilityKeys() []string {
	if !p.capability {
		return nil
	}
	return []string{plugin.CapabilityKeySyncSource}
}
func (p fakeRegistrySyncPlugin) DispatchCapability(context.Context, plugin.CapabilityRequest) (plugin.CapabilityResult, error) {
	return plugin.CapabilityResult{}, errors.New("not invoked in status tests")
}

func TestSyncSource_ResolveBranches(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()
	env.plugin.granted = map[string]bool{plugin.PermissionSyncSource: true}
	require.NoError(t, env.settings.Set(ctx, syncProviderKey, `{"kind":"sync.source","pluginId":"fake-sync","id":"default"}`))

	newSvc := func(reg *plugin.Registry) service.SyncSourceService {
		return service.NewSyncSourceService(service.SyncSourceDeps{
			Plugins:   env.plugin,
			Providers: service.NewProviderService(reg, env.settings),
			Registry:  reg,
			Settings:  env.settings,
			Sync:      env.syncRepo,
			Feeds:     env.feeds,
			Folders:   env.folders,
			Entries:   env.entries,
		}, service.WithSyncSourceAutoCooldown(0), service.WithSyncSourceFlushDebounce(time.Hour))
	}

	t.Run("plugin missing", func(t *testing.T) {
		reg := plugin.NewRegistry()
		svc := newSvc(reg)
		st, err := svc.Status(ctx)
		require.NoError(t, err)
		require.True(t, st.Configured)
		require.False(t, st.Enabled)
		require.Contains(t, st.Reason, "未安装")
		_, err = svc.TriggerSync(ctx)
		require.ErrorIs(t, err, service.ErrSyncSourceDisabled)
	})

	t.Run("plugin disabled", func(t *testing.T) {
		reg := plugin.NewRegistry()
		require.NoError(t, reg.Register(fakeRegistrySyncPlugin{id: "fake-sync", label: "Fake Sync", capability: true, withProvider: true}))
		reg.SetEnabled("fake-sync", false)
		svc := newSvc(reg)
		st, err := svc.Status(ctx)
		require.NoError(t, err)
		require.True(t, st.Configured)
		require.False(t, st.Enabled)
		require.Contains(t, st.Reason, "已停用")
		_, err = svc.TriggerSync(ctx)
		require.ErrorIs(t, err, service.ErrSyncSourceDisabled)
	})

	t.Run("capability missing", func(t *testing.T) {
		reg := plugin.NewRegistry()
		require.NoError(t, reg.Register(fakeRegistrySyncPlugin{id: "fake-sync", label: "Fake Sync", capability: false, withProvider: true}))
		svc := newSvc(reg)
		st, err := svc.Status(ctx)
		require.NoError(t, err)
		require.True(t, st.Configured)
		require.False(t, st.Enabled)
		require.Contains(t, st.Reason, "未注册")
		_, err = svc.TriggerSync(ctx)
		require.ErrorIs(t, err, service.ErrSyncSourceCapabilityMissing)
	})

	t.Run("enabled and usable", func(t *testing.T) {
		reg := plugin.NewRegistry()
		require.NoError(t, reg.Register(fakeRegistrySyncPlugin{id: "fake-sync", label: "Fake Sync", capability: true, withProvider: true}))
		svc := newSvc(reg)
		st, err := svc.Status(ctx)
		require.NoError(t, err)
		require.True(t, st.Configured)
		require.True(t, st.Enabled)
		require.Equal(t, "Fake Sync", st.Label)
		require.Equal(t, "fake-sync", st.PluginID)
		require.Equal(t, "default", st.ProviderID)
	})

	t.Run("provider descriptor missing", func(t *testing.T) {
		reg := plugin.NewRegistry()
		require.NoError(t, reg.Register(fakeRegistrySyncPlugin{id: "fake-sync", label: "Fake Sync", capability: true, withProvider: false}))
		svc := newSvc(reg)
		st, err := svc.Status(ctx)
		require.NoError(t, err)
		require.True(t, st.Configured)
		require.False(t, st.Enabled)
		require.Contains(t, st.Reason, "Provider 不可用")
	})

	t.Run("kind mismatch", func(t *testing.T) {
		require.NoError(t, env.settings.Set(ctx, syncProviderKey, `{"kind":"other.kind","pluginId":"fake-sync","id":"default"}`))
		defer env.settings.Set(ctx, syncProviderKey, `{"kind":"sync.source","pluginId":"fake-sync","id":"default"}`)
		reg := plugin.NewRegistry()
		require.NoError(t, reg.Register(fakeRegistrySyncPlugin{id: "fake-sync", label: "Fake Sync", capability: true, withProvider: true}))
		svc := newSvc(reg)
		st, err := svc.Status(ctx)
		require.NoError(t, err)
		require.False(t, st.Configured)
		require.Contains(t, st.Reason, "类型不匹配")
		_, err = svc.TriggerSync(ctx)
		require.ErrorIs(t, err, service.ErrSyncSourceNotConfigured)
	})
}

// TestSyncSource_Pull_EmitsBulkChangedEvent 同步源一轮拉取入库完成后只发一次
// entries.bulk_changed 汇总事件（Count=新增+更新条目数），不逐条 entry.created/updated；
// 本轮未触及条目时不发汇总事件。
func TestSyncSource_Pull_EmitsBulkChangedEvent(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()

	// 首轮只建订阅。
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c1", Done: true, ReplaceFeeds: true, Feeds: []plugin.SyncFeed{
			{Key: "f1", URL: "https://example.com/feed.xml", Title: "Feed"},
		}}), nil
	})
	_, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	feed, err := env.feeds.FindByURL(ctx, "https://example.com/feed.xml")
	require.NoError(t, err)

	// 预置 e1：本轮远端内容变了（走更新分支）；e2 为全新条目。
	oneTitle, oneBody := "One", "old body"
	testutil.SeedEntry(t, env.db, model.Entry{
		FeedID:  feed.ID,
		Hash:    shaHex("https://example.com/1"),
		Title:   &oneTitle,
		URL:     syncStrPtr("https://example.com/1"),
		Content: &oneBody,
	})

	pub := &bulkEventCapture{}
	service.SetPluginEventBus(pub)
	t.Cleanup(func() { service.SetPluginEventBus(nil) })

	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c2", Done: true, Entries: []plugin.SyncEntry{
			{Key: "e1", FeedKey: "f1", URL: "https://example.com/1", Title: "One", Content: "body1"},
			{Key: "e2", FeedKey: "f1", URL: "https://example.com/2", Title: "Two", Content: "body2"},
		}}), nil
	})
	summary, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	require.Equal(t, 1, summary.New[feed.ID], "e2 为新增")
	require.Equal(t, 1, summary.Updated[feed.ID], "e1 内容变化走更新")

	events := pub.take()
	bulk := bulkEvents(events, plugin.EventEntriesBulkChanged)
	require.Len(t, bulk, 1, "一轮同步只发一次汇总事件，不在循环内逐条发")
	var payload plugin.EventEntriesBulkChangedPayload
	require.NoError(t, json.Unmarshal(bulk[0].Payload, &payload))
	require.Equal(t, "sync_source_pull", payload.Op)
	require.Equal(t, 2, payload.Count)
	require.Equal(t, "sync_source", payload.Source)

	// 本路径不逐条发 entry.created / entry.updated（沿用既有语义）。
	require.Empty(t, bulkEvents(events, plugin.EventEntryCreated))
	require.Empty(t, bulkEvents(events, plugin.EventEntryUpdated))

	// 空拉：本轮未触及条目，不发汇总事件。
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c3", Done: true, Entries: nil}), nil
	})
	_, err = env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	require.Empty(t, bulkEvents(pub.take(), plugin.EventEntriesBulkChanged))
}
