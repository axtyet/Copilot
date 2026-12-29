package service_test

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

const convertPluginID = "fake-sync-source"

type convertFixture struct {
	t          *testing.T
	env        *syncTestEnv
	server     *httptest.Server
	feedURL    string
	entryURL   string
	feedID     int64
	entryID    int64
	folderID   int64
	otherFeed  int64
	refreshHit chan struct{}
	mu         sync.Mutex
	refreshCnt int
	refreshBy  map[string]int
	refreshErr map[string]error
}

// newConvertFixture 搭一个非 Miniflux 的通用 sync.source fixture：本地托管 feed + 历史条目 +
// 四条额外字段 + 映射/outbox，本地 RSS 地址由 httptest 提供。
func newConvertFixture(t *testing.T) *convertFixture {
	t.Helper()
	ctx := context.Background()
	f := &convertFixture{
		t:          t,
		refreshHit: make(chan struct{}, 128),
		refreshBy:  make(map[string]int),
		refreshErr: make(map[string]error),
	}
	var serverURL string
	f.server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		path := r.URL.Path
		isMain := path == "/feed.xml"
		isExtra := strings.HasPrefix(path, "/feed-") && strings.HasSuffix(path, ".xml")
		if !isMain && !isExtra {
			http.NotFound(w, r)
			return
		}
		f.mu.Lock()
		f.refreshCnt++
		f.refreshBy[path]++
		refreshErr := f.refreshErr[path]
		f.mu.Unlock()
		if refreshErr != nil {
			http.Error(w, refreshErr.Error(), http.StatusInternalServerError)
			return
		}
		select {
		case f.refreshHit <- struct{}{}:
		default:
		}
		w.Header().Set("Content-Type", "application/rss+xml; charset=utf-8")
		if isMain {
			_, _ = fmt.Fprintf(w, `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel>
<title>本地原订阅</title>
<link>https://site.example</link>
<description>本地描述</description>
<item>
  <guid isPermaLink="false">local-guid-after-convert</guid>
  <title>本地刷新后的标题</title>
  <link>%s/post-1</link>
  <description>正文</description>
</item>
</channel></rss>`, serverURL)
			return
		}
		slug := strings.TrimSuffix(strings.TrimPrefix(path, "/feed-"), ".xml")
		_, _ = fmt.Fprintf(w, `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel>
<title>本地刷新-%s</title>
<link>https://site.example/%s</link>
<description>本地描述</description>
<item>
  <guid isPermaLink="false">local-guid-%s</guid>
  <title>本地刷新-%s-条目</title>
  <link>%s/post-%s</link>
  <description>正文</description>
</item>
</channel></rss>`, slug, slug, slug, slug, serverURL, slug)
	}))
	t.Cleanup(f.server.Close)
	serverURL = f.server.URL

	env := newSyncTestEnv(t, nil)
	f.env = env
	require.NoError(t, env.settings.Set(ctx, syncProviderKey, `{"kind":"sync.source","pluginId":"`+convertPluginID+`","id":"default"}`))

	f.folderID = testutil.SeedFolder(t, env.db, "技术", nil, "article")
	f.feedURL = serverURL + "/feed.xml"
	f.entryURL = serverURL + "/post-1"

	title := "本地原订阅"
	site := "https://site.example"
	desc := "本地描述"
	icon := "icons/local-original.png"
	etag := `"old-etag"`
	lastMod := "Mon, 01 Jan 2024 00:00:00 GMT"
	f.feedID = testutil.SeedFeed(t, env.db, model.Feed{
		FolderID: &f.folderID, Title: title, URL: f.feedURL, SiteURL: &site, Description: &desc,
		Type: "picture", IconPath: &icon, ETag: &etag, LastModified: &lastMod,
	})
	_, err := env.db.ExecContext(ctx, `UPDATE feeds SET source_type = ?, sync_fields = ? WHERE id = ?`,
		model.FeedSourcePlugin, `{"scraper_rules":"scrape-a","keeplist_rules":"keep-b","blocklist_rules":"block-c","rewrite_rules":"rewrite-d"}`, f.feedID)
	require.NoError(t, err)
	// 本地展示覆盖：自动翻译开启（转换与刷新都必须保留）。
	_, err = env.db.ExecContext(ctx, `UPDATE feeds SET auto_translate = 1, auto_summary = 0, reader_mode = 1, quality_auto_score = 1 WHERE id = ?`, f.feedID)
	require.NoError(t, err)

	entryTitle := "原有历史条目"
	f.entryID = testutil.SeedEntry(t, env.db, model.Entry{
		FeedID: f.feedID, Hash: "legacy-remote-guid-hash", Title: &entryTitle, URL: &f.entryURL,
		Read: true, Starred: true,
	})
	require.NoError(t, env.syncRepo.UpsertFeedLink(ctx, convertPluginID, "remote-1", f.feedID, "2026-01-01T00:00:00Z"))
	require.NoError(t, env.syncRepo.UpsertEntryLink(ctx, convertPluginID, "remote-entry-1", f.entryID, f.feedID, true, true, "2026-01-01T00:00:00Z"))
	ok, err := env.syncRepo.EnqueueOutbox(ctx, convertPluginID, f.entryID, "read", "2026-01-01T00:00:00Z")
	require.NoError(t, err)
	require.True(t, ok)

	// 第二个仍在托管的订阅：用于验证脱离是逐订阅的，不影响其它订阅同步。
	// URL 指向同一本地 httptest 服务（/feed-other.xml），批量转换后的本地刷新不会外打网络。
	otherURL := serverURL + "/feed-other.xml"
	otherTitle := "仍在托管的订阅"
	f.otherFeed = testutil.SeedFeed(t, env.db, model.Feed{Title: otherTitle, URL: otherURL})
	_, err = env.db.ExecContext(ctx, `UPDATE feeds SET source_type = ? WHERE id = ?`, model.FeedSourcePlugin, f.otherFeed)
	require.NoError(t, err)
	require.NoError(t, env.syncRepo.UpsertFeedLink(ctx, convertPluginID, "remote-keep", f.otherFeed, "2026-01-01T00:00:00Z"))
	return f
}

// seedExtraManagedFeed 在 fixture 的本地测试服务上再种一条托管订阅（带历史条目/映射/outbox）。
// pluginID 可传其它同步源插件，用于验证批量转换只作用于目标插件。
func (f *convertFixture) seedExtraManagedFeed(pluginID, remoteKey, slug string) (feedID, entryID int64) {
	f.t.Helper()
	ctx := context.Background()
	surf := f.server.URL
	title := "托管订阅-" + slug
	feedID = testutil.SeedFeed(f.t, f.env.db, model.Feed{
		FolderID: &f.folderID,
		Title:    title,
		URL:      surf + "/feed-" + slug + ".xml",
	})
	_, err := f.env.db.ExecContext(ctx, `UPDATE feeds SET source_type = ?, sync_fields = ? WHERE id = ?`,
		model.FeedSourcePlugin, `{"scraper_rules":"scrape-`+slug+`"}`, feedID)
	require.NoError(f.t, err)
	entryTitle := "历史条目-" + slug
	entryURL := surf + "/post-" + slug
	entryID = testutil.SeedEntry(f.t, f.env.db, model.Entry{
		FeedID: feedID, Hash: "legacy-" + slug, Title: &entryTitle, URL: &entryURL,
		Read: true, Starred: false,
	})
	require.NoError(f.t, f.env.syncRepo.UpsertFeedLink(ctx, pluginID, remoteKey, feedID, "2026-01-01T00:00:00Z"))
	require.NoError(f.t, f.env.syncRepo.UpsertEntryLink(ctx, pluginID, "remote-entry-"+slug, entryID, feedID, true, false, "2026-01-01T00:00:00Z"))
	ok, err := f.env.syncRepo.EnqueueOutbox(ctx, pluginID, entryID, "read", "2026-01-01T00:00:00Z")
	require.NoError(f.t, err)
	require.True(f.t, ok)
	return feedID, entryID
}

func (f *convertFixture) refreshCount(path string) int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.refreshBy[path]
}

func (f *convertFixture) waitLocalRefresh() {
	f.t.Helper()
	select {
	case <-f.refreshHit:
	case <-time.After(3 * time.Second):
		f.t.Fatal("转换后没有触发本地 RSS 刷新")
	}
	require.Eventually(f.t, func() bool {
		entry, err := f.env.entries.GetByID(context.Background(), f.entryID)
		return err == nil && entry.Title != nil && *entry.Title == "本地刷新后的标题"
	}, 3*time.Second, 20*time.Millisecond, "等待本地刷新完成")
}

func (f *convertFixture) count(query string, args ...interface{}) int {
	f.t.Helper()
	var n int
	require.NoError(f.t, f.env.db.QueryRowContext(context.Background(), query, args...).Scan(&n))
	return n
}

func TestSyncSource_ConvertManagedFeedToLocal_DetachesWithoutRemoteCallAndKeepsData(t *testing.T) {
	f := newConvertFixture(t)
	ctx := context.Background()
	env := f.env

	// 转换本身零远端调用：清空此前请求记录后再调用。
	env.plugin.mu.Lock()
	env.plugin.requests = nil
	env.plugin.mu.Unlock()

	updated, err := env.svc.ConvertManagedFeedToLocal(ctx, f.feedID, convertPluginID)
	require.NoError(t, err)
	require.Equal(t, f.feedID, updated.ID)
	require.Equal(t, model.FeedSourceRSS, updated.SourceType)
	require.Empty(t, updated.SyncFields, "四条规则不迁移，syncFields 必须清空")

	// 转换只做本地事务：没有任何插件请求（尤其没有远端 delete/unsubscribe）。
	env.plugin.mu.Lock()
	requests := append([]plugin.SyncRequest(nil), env.plugin.requests...)
	env.plugin.mu.Unlock()
	require.Empty(t, requests, "转换为本地订阅不得访问或取消远端同步源")

	// 本地字段/展示设置/文件夹/标题/siteUrl/描述/类型/图标保留。
	got, err := env.feeds.GetByID(ctx, f.feedID)
	require.NoError(t, err)
	require.Equal(t, "本地原订阅", got.Title)
	require.Equal(t, f.feedURL, got.URL)
	require.Equal(t, "https://site.example", *got.SiteURL)
	require.Equal(t, "本地描述", *got.Description)
	require.Equal(t, "picture", got.Type)
	require.Equal(t, "icons/local-original.png", *got.IconPath)
	require.Equal(t, f.folderID, *got.FolderID)
	require.NotNil(t, got.AutoTranslate)
	require.True(t, *got.AutoTranslate)
	require.NotNil(t, got.AutoSummary)
	require.False(t, *got.AutoSummary)
	require.NotNil(t, got.ReaderMode)
	require.True(t, *got.ReaderMode)
	require.NotNil(t, got.QualityAutoScore)
	require.True(t, *got.QualityAutoScore)
	require.Nil(t, got.ETag, "条件请求缓存需清空，转换后按原始 RSS 重新抓取")
	require.Nil(t, got.LastModified)

	// 映射/条目映射/outbox 清理 + durable exclusion 写入；事务后无残留。
	link, err := env.syncRepo.GetFeedLinkByFeedID(ctx, f.feedID)
	require.NoError(t, err)
	require.Nil(t, link)
	require.Equal(t, 0, f.count(`SELECT COUNT(*) FROM plugin_sync_entries WHERE feed_id = ?`, f.feedID))
	require.Equal(t, 0, f.count(`SELECT COUNT(*) FROM plugin_sync_outbox WHERE entry_id = ?`, f.entryID))
	detached, err := env.syncRepo.GetDetachedFeedByFeedID(ctx, f.feedID)
	require.NoError(t, err)
	require.NotNil(t, detached)
	require.Equal(t, convertPluginID, detached.PluginID)
	require.Equal(t, "remote-1", detached.RemoteFeedKey)
	// 另一托管订阅未被波及。
	keepLink, err := env.syncRepo.GetFeedLinkByFeedID(ctx, f.otherFeed)
	require.NoError(t, err)
	require.NotNil(t, keepLink)

	// 转换后触发本地刷新：历史条目按 URL 兜底就地升级 hash，不产生重复且保留已读/星标。
	f.waitLocalRefresh()
	entry, err := env.entries.GetByID(ctx, f.entryID)
	require.NoError(t, err)
	require.True(t, entry.Read)
	require.True(t, entry.Starred)
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ?`, f.feedID), "本地刷新不得产生重复条目")
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ? AND url = ?`, f.feedID, f.entryURL))
	entryLink, err := env.syncRepo.GetEntryLink(ctx, convertPluginID, "remote-entry-1")
	require.NoError(t, err)
	require.Nil(t, entryLink, "entry 映射应已清理")
	// 转换后 outbox 不再写回（entry 映射已清，EnqueueOutbox 返回 false）。
	queued, err := env.syncRepo.EnqueueOutbox(ctx, convertPluginID, f.entryID, "star", "2026-01-01T00:00:00Z")
	require.NoError(t, err)
	require.False(t, queued)

	// 幂等：再次转换同一托管订阅（同一插件）仍成功、不新增重复订阅/重复脱离记录。
	again, err := env.svc.ConvertManagedFeedToLocal(ctx, f.feedID, convertPluginID)
	require.NoError(t, err)
	require.Equal(t, f.feedID, again.ID)
	require.Equal(t, model.FeedSourceRSS, again.SourceType)
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM plugin_sync_detached_feeds WHERE feed_id = ?`, f.feedID))
	require.Equal(t, 2, f.count(`SELECT COUNT(*) FROM feeds`), "不得新建重复订阅")
}

func TestSyncSource_ConvertManagedFeedToLocal_RejectsOtherPluginAndLocalFeed(t *testing.T) {
	f := newConvertFixture(t)
	ctx := context.Background()
	env := f.env

	_, err := env.svc.ConvertManagedFeedToLocal(ctx, f.feedID, "other-sync-plugin")
	require.ErrorIs(t, err, service.ErrFeedManagedByOtherPlugin)
	// 失败不留半转换状态：仍归原插件托管、字段/映射/outbox 全在。
	got, gerr := env.feeds.GetByID(ctx, f.feedID)
	require.NoError(t, gerr)
	require.Equal(t, model.FeedSourcePlugin, got.SourceType)
	require.Len(t, got.SyncFields, 4)
	link, lerr := env.syncRepo.GetFeedLinkByFeedID(ctx, f.feedID)
	require.NoError(t, lerr)
	require.NotNil(t, link)
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM plugin_sync_entries WHERE feed_id = ?`, f.feedID))
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM plugin_sync_outbox WHERE entry_id = ?`, f.entryID))

	// 普通本地订阅（从未被托管）拒绝转换。
	localID := testutil.SeedFeed(t, env.db, model.Feed{Title: "本地 RSS", URL: "https://local.example/feed.xml"})
	_, err = env.svc.ConvertManagedFeedToLocal(ctx, localID, convertPluginID)
	require.ErrorIs(t, err, service.ErrFeedNotManaged)
	// 不存在的订阅返回 ErrNotFound。
	_, err = env.svc.ConvertManagedFeedToLocal(ctx, 999999, convertPluginID)
	require.ErrorIs(t, err, service.ErrNotFound)
}

func TestSyncSource_ConvertManagedFeedToLocal_NextSyncDoesNotReattachOrDelete(t *testing.T) {
	f := newConvertFixture(t)
	ctx := context.Background()
	env := f.env

	_, err := env.svc.ConvertManagedFeedToLocal(ctx, f.feedID, convertPluginID)
	require.NoError(t, err)
	f.waitLocalRefresh()
	// 记录本地转换后的快照（URL 被改成远端新 URL 也不得被 apply）。
	before, err := env.feeds.GetByID(ctx, f.feedID)
	require.NoError(t, err)
	entryCountBefore := f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ?`, f.feedID)

	pullWith := func(pull plugin.SyncPullResult) {
		env.plugin.setHandler(func(_ context.Context, _ plugin.SyncRequest) (plugin.SyncResponse, error) {
			return syncResp(pull), nil
		})
		_, err := env.svc.SyncIfConfigured(ctx)
		require.NoError(t, err)
	}
	assertConvertedLocal := func(expectedFeedCount int) {
		t.Helper()
		got, gerr := env.feeds.GetByID(ctx, f.feedID)
		require.NoError(t, gerr)
		require.Equal(t, model.FeedSourceRSS, got.SourceType)
		require.Empty(t, got.SyncFields)
		require.Equal(t, before.URL, got.URL)
		require.Equal(t, before.Title, got.Title)
		require.Equal(t, expectedFeedCount, f.count(`SELECT COUNT(*) FROM feeds`), "不得因远端订阅产生重复本地订阅")
		require.Equal(t, 0, f.count(`SELECT COUNT(*) FROM plugin_sync_feeds WHERE feed_id = ?`, f.feedID))
		require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM plugin_sync_detached_feeds WHERE feed_id = ?`, f.feedID))
	}
	syncBoth := func(remoteFeed plugin.SyncFeed, entries []plugin.SyncEntry) plugin.SyncPullResult {
		keepURL := "https://other.example/feed.xml"
		keepTitle := "仍在托管的订阅-远端改名"
		feeds := []plugin.SyncFeed{remoteFeed, {Key: "remote-keep", URL: keepURL, Title: keepTitle}}
		return plugin.SyncPullResult{ReplaceFeeds: true, Feeds: feeds, Entries: entries, Done: true}
	}

	// 1) 同 remote key、同 URL 再次拉到 + 远端改标题/字段/URL + 带新条目：忽略该 key，不 apply、不入库；
	//    另一条仍在托管的订阅照常更新/入库。
	pullWith(syncBoth(plugin.SyncFeed{
		Key: "remote-1", URL: "https://changed.example/feed.xml", Title: "远端改名", Fields: map[string]string{"scraper_rules": "new"},
	}, []plugin.SyncEntry{
		{Key: "remote-entry-new", FeedKey: "remote-1", URL: "https://changed.example/new", Title: "不应入库"},
		{Key: "keep-entry-new", FeedKey: "remote-keep", URL: "https://other.example/new", Title: "托管订阅新条目"},
	}))
	assertConvertedLocal(2)
	require.Equal(t, entryCountBefore, f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ?`, f.feedID), "已脱离订阅的远端条目不得入库")
	require.Equal(t, 0, f.count(`SELECT COUNT(*) FROM plugin_sync_entries WHERE feed_id = ?`, f.feedID))
	keep, err := env.feeds.GetByID(ctx, f.otherFeed)
	require.NoError(t, err)
	require.Equal(t, "仍在托管的订阅-远端改名", keep.Title)
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ?`, f.otherFeed), "其它托管订阅仍应正常同步")
	st, err := env.svc.Status(ctx)
	require.NoError(t, err)
	require.Empty(t, st.LastWarning, "已脱离订阅的条目/对账应静默跳过，不产生异常 warning")

	// 2) 同 URL 的新 remote key：不得接管已转换的本地订阅（按冲突跳过）。
	pullWith(plugin.SyncPullResult{
		ReplaceFeeds: true,
		Feeds: []plugin.SyncFeed{
			{Key: "remote-2-new-key", URL: before.URL, Title: "同 URL 新 key"},
			{Key: "remote-keep", URL: "https://other.example/feed.xml", Title: "仍在托管的订阅-远端改名"},
		},
		Done: true,
	})
	assertConvertedLocal(2)
	st, err = env.svc.Status(ctx)
	require.NoError(t, err)
	require.Contains(t, st.LastWarning, "已脱离同步源")
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM feeds WHERE url = ?`, before.URL))

	// 3) 远端修改字段（同 key，标题/字段/分类变化）：仍忽略，本地字段原样保留。
	pullWith(syncBoth(plugin.SyncFeed{
		Key: "remote-1", URL: before.URL, Title: "再次改名", Folder: "远端新分类",
		Fields: map[string]string{"keeplist_rules": "keep-new", "blocklist_rules": "block-new"},
	}, nil))
	assertConvertedLocal(2)

	// 4) 远端删除该订阅（ReplaceFeeds=true 且远端没有它）：已转换的本地订阅不得被删除；
	//    仍在托管的订阅（远端也缺失）按原语义被清理。
	pullWith(plugin.SyncPullResult{ReplaceFeeds: true, Feeds: nil, Done: true})
	assertConvertedLocal(1)
	require.Equal(t, entryCountBefore, f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ?`, f.feedID))
	_, err = env.feeds.GetByID(ctx, f.otherFeed)
	require.ErrorIs(t, err, sql.ErrNoRows, "未脱离的远端缺失订阅仍按原逻辑删除")

	// 5) 同步源状态/统计仍正常，且不再把已脱离订阅计入映射。
	st, err = env.svc.Status(ctx)
	require.NoError(t, err)
	require.Equal(t, 0, st.PendingChanges)
}

func TestSyncSource_ConvertManagedFeedToLocal_WaitsForRunningSyncAndBlocksNewSync(t *testing.T) {
	f := newConvertFixture(t)
	ctx := context.Background()
	env := f.env

	entered := make(chan struct{})
	release := make(chan struct{})
	var pulled atomic.Int32
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		if req.Op == plugin.SyncOpPull {
			if pulled.Add(1) == 1 {
				close(entered)
				<-release
			}
		}
		return syncResp(plugin.SyncPullResult{
			ReplaceFeeds: true,
			Feeds: []plugin.SyncFeed{
				{Key: "remote-1", URL: f.feedURL, Title: "同步中标题"},
				{Key: "remote-keep", URL: "https://other.example/feed.xml", Title: "仍在托管"},
			},
			Done: true,
		}), nil
	})

	started, err := env.svc.TriggerSync(ctx)
	require.NoError(t, err)
	require.True(t, started)
	select {
	case <-entered:
	case <-time.After(2 * time.Second):
		t.Fatal("同步未进入 pull")
	}

	convertDone := make(chan error, 1)
	go func() {
		_, cerr := env.svc.ConvertManagedFeedToLocal(ctx, f.feedID, convertPluginID)
		convertDone <- cerr
	}()

	// 同步仍在跑：转换必须等待，期间订阅仍是插件托管，新的同步触发被单飞拒绝。
	select {
	case cerr := <-convertDone:
		t.Fatalf("同步运行中转换不应提前完成: %v", cerr)
	case <-time.After(150 * time.Millisecond):
	}
	got, err := env.feeds.GetByID(ctx, f.feedID)
	require.NoError(t, err)
	require.Equal(t, model.FeedSourcePlugin, got.SourceType)
	startedAgain, err := env.svc.TriggerSync(ctx)
	require.NoError(t, err)
	require.False(t, startedAgain)

	close(release)
	select {
	case cerr := <-convertDone:
		require.NoError(t, cerr)
	case <-time.After(3 * time.Second):
		t.Fatal("同步结束后转换未完成")
	}
	got, err = env.feeds.GetByID(ctx, f.feedID)
	require.NoError(t, err)
	require.Equal(t, model.FeedSourceRSS, got.SourceType)
	require.Empty(t, got.SyncFields)
	f.waitLocalRefresh()
	// 同步期间插件的 pull 已经完成，转换没有发出任何额外的远端写操作（没有 delete/unsubscribe）。
	env.plugin.mu.Lock()
	for _, req := range env.plugin.requests {
		require.NotEqual(t, plugin.SyncOpFeedDelete, req.Op, "转换不得取消远端订阅")
	}
	env.plugin.mu.Unlock()
}

func TestSyncSource_ConvertManagedFeedToLocal_RejectsStaleOrWrongOwnerRepositoryState(t *testing.T) {
	f := newConvertFixture(t)
	ctx := context.Background()
	env := f.env
	// 绕过服务层预检直接验证仓储事务归属校验：失败必须整体回滚（无半转换状态）。
	err := env.syncRepo.DetachFeedToLocal(ctx, "other-plugin", f.feedID, "2026-01-01T00:00:00Z")
	require.True(t, errors.Is(err, repository.ErrSyncFeedOwnershipMismatch))
	got, gerr := env.feeds.GetByID(ctx, f.feedID)
	require.NoError(t, gerr)
	require.Equal(t, model.FeedSourcePlugin, got.SourceType)
	link, lerr := env.syncRepo.GetFeedLinkByFeedID(ctx, f.feedID)
	require.NoError(t, lerr)
	require.NotNil(t, link)

	// 映射已不存在时转换返回 ErrFeedNotManaged，且不改订阅。
	require.NoError(t, env.syncRepo.DeleteFeedLink(ctx, convertPluginID, "remote-1"))
	_, err = env.svc.ConvertManagedFeedToLocal(ctx, f.feedID, convertPluginID)
	require.ErrorIs(t, err, service.ErrFeedNotManaged)
	got, err = env.feeds.GetByID(ctx, f.feedID)
	require.NoError(t, err)
	require.Equal(t, model.FeedSourcePlugin, got.SourceType)

	// 防脏映射：若脱离记录存在但映射表意外残留，下一次 pull 时 activeFeedLinks 清掉残留映射并忽略 key，
	// 不会重新 apply / 接管，也不会删除本地订阅。
	_, err = env.db.ExecContext(ctx, `UPDATE feeds SET source_type = ?, sync_fields = '{}' WHERE id = ?`, model.FeedSourceRSS, f.feedID)
	require.NoError(t, err)
	_, err = env.db.ExecContext(ctx, `INSERT INTO plugin_sync_detached_feeds (plugin_id, remote_feed_key, feed_id, detached_at) VALUES (?, ?, ?, ?)`, convertPluginID, "remote-1", f.feedID, "2026-01-01T00:00:00Z")
	require.NoError(t, err)
	require.NoError(t, env.syncRepo.UpsertFeedLink(ctx, convertPluginID, "remote-1", f.feedID, "2026-01-01T00:00:00Z"))
	env.plugin.setHandler(func(_ context.Context, _ plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{
			ReplaceFeeds: true,
			Feeds:        []plugin.SyncFeed{{Key: "remote-1", URL: f.feedURL, Title: "脏映射回归"}},
			Done:         true,
		}), nil
	})
	_, err = env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	got, err = env.feeds.GetByID(ctx, f.feedID)
	require.NoError(t, err)
	require.Equal(t, model.FeedSourceRSS, got.SourceType)
	require.Equal(t, "本地原订阅", got.Title)
	require.Equal(t, 0, f.count(`SELECT COUNT(*) FROM plugin_sync_feeds WHERE feed_id = ?`, f.feedID))
}

func TestSyncSource_ConvertFeedToLocal_HostNativeSingleNoPluginEntry(t *testing.T) {
	f := newConvertFixture(t)
	ctx := context.Background()
	env := f.env

	// 宿主原生单条入口不再传 ownerPluginID；归属由当前映射自动解析。
	env.plugin.mu.Lock()
	env.plugin.requests = nil
	env.plugin.mu.Unlock()

	updated, err := env.svc.ConvertFeedToLocal(ctx, f.feedID)
	require.NoError(t, err)
	require.Equal(t, f.feedID, updated.ID)
	require.Equal(t, model.FeedSourceRSS, updated.SourceType)
	require.Empty(t, updated.SyncFields)

	env.plugin.mu.Lock()
	require.Empty(t, env.plugin.requests, "宿主原生单条转换不得调用插件能力或远端接口")
	env.plugin.mu.Unlock()

	// 重复点击幂等：不再触碰数据、返回同一订阅。
	again, err := env.svc.ConvertFeedToLocal(ctx, f.feedID)
	require.NoError(t, err)
	require.Equal(t, f.feedID, again.ID)
	require.Equal(t, model.FeedSourceRSS, again.SourceType)
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM plugin_sync_detached_feeds WHERE feed_id = ?`, f.feedID))

	// 普通本地 RSS 从未被托管：拒绝。
	localID := testutil.SeedFeed(t, env.db, model.Feed{Title: "纯本地 RSS", URL: "https://local-only.example/feed.xml"})
	_, err = env.svc.ConvertFeedToLocal(ctx, localID)
	require.ErrorIs(t, err, service.ErrFeedNotManaged)
	// 不存在的订阅返回 ErrNotFound。
	_, err = env.svc.ConvertFeedToLocal(ctx, 999999)
	require.ErrorIs(t, err, service.ErrNotFound)

	f.waitLocalRefresh()
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ?`, f.feedID))
}

func TestSyncSource_ConvertAllManagedFeedsToLocal_ConvertsOnlyTargetPluginAndKeepsData(t *testing.T) {
	f := newConvertFixture(t)
	ctx := context.Background()
	env := f.env

	// 另一个同步源插件也有一条托管订阅：批量必须只作用于目标插件。
	otherPluginFeed, otherPluginEntry := f.seedExtraManagedFeed("other-sync-source", "other-remote-1", "other-plugin")

	counts, err := env.svc.ManagedFeedCounts(ctx)
	require.NoError(t, err)
	require.Equal(t, 2, counts[convertPluginID])
	require.Equal(t, 1, counts["other-sync-source"])

	// 转换本身零远端调用：清空此前请求记录后再调用。
	env.plugin.mu.Lock()
	env.plugin.requests = nil
	env.plugin.mu.Unlock()

	res, err := env.svc.ConvertAllManagedFeedsToLocal(ctx, convertPluginID)
	require.NoError(t, err)
	require.Equal(t, convertPluginID, res.PluginID)
	require.Equal(t, 2, res.Converted)
	require.ElementsMatch(t, []int64{f.feedID, f.otherFeed}, res.FeedIDs)

	env.plugin.mu.Lock()
	require.Empty(t, env.plugin.requests, "批量转换为本地订阅不得访问/取消远端同步源")
	env.plugin.mu.Unlock()

	// 两条托管订阅均转成本地 RSS，保留文件夹与本地展示覆盖；同步源额外字段清空。
	for _, feedID := range []int64{f.feedID, f.otherFeed} {
		got, gerr := env.feeds.GetByID(ctx, feedID)
		require.NoError(t, gerr)
		require.Equal(t, model.FeedSourceRSS, got.SourceType)
		require.Empty(t, got.SyncFields)
		link, lerr := env.syncRepo.GetFeedLinkByFeedID(ctx, feedID)
		require.NoError(t, lerr)
		require.Nil(t, link)
		detached, derr := env.syncRepo.GetDetachedFeedByFeedID(ctx, feedID)
		require.NoError(t, derr)
		require.NotNil(t, detached)
		require.Equal(t, convertPluginID, detached.PluginID)
		require.Equal(t, 0, f.count(`SELECT COUNT(*) FROM plugin_sync_entries WHERE feed_id = ?`, feedID))
	}
	mainFeed, err := env.feeds.GetByID(ctx, f.feedID)
	require.NoError(t, err)
	require.NotNil(t, mainFeed.AutoTranslate)
	require.True(t, *mainFeed.AutoTranslate)
	require.Equal(t, f.folderID, *mainFeed.FolderID)
	require.Equal(t, 0, f.count(`SELECT COUNT(*) FROM plugin_sync_outbox WHERE entry_id = ?`, f.entryID))
	require.Equal(t, 0, f.count(`SELECT COUNT(*) FROM plugin_sync_entries WHERE entry_id = ?`, f.entryID))

	// 另一个插件的托管订阅原样保留（source_type/映射/额外字段/条目映射/outbox 均不动）。
	kept, err := env.feeds.GetByID(ctx, otherPluginFeed)
	require.NoError(t, err)
	require.Equal(t, model.FeedSourcePlugin, kept.SourceType)
	require.Equal(t, "scrape-other-plugin", kept.SyncFields["scraper_rules"])
	keptLink, err := env.syncRepo.GetFeedLinkByFeedID(ctx, otherPluginFeed)
	require.NoError(t, err)
	require.NotNil(t, keptLink)
	require.Equal(t, "other-sync-source", keptLink.PluginID)
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM plugin_sync_entries WHERE feed_id = ?`, otherPluginFeed))
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM plugin_sync_outbox WHERE entry_id = ?`, otherPluginEntry))

	// 批量后只触发一次范围刷新（各源只抓一次），历史条目就地更新、不产生重复。
	require.Eventually(t, func() bool {
		entry, eerr := env.entries.GetByID(ctx, f.entryID)
		return eerr == nil && entry.Title != nil && *entry.Title == "本地刷新后的标题"
	}, 4*time.Second, 20*time.Millisecond)
	require.Eventually(t, func() bool {
		return f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ?`, f.otherFeed) == 1
	}, 4*time.Second, 20*time.Millisecond)
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ?`, f.feedID))
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ? AND url = ?`, f.feedID, f.entryURL))
	require.Equal(t, 1, f.refreshCount("/feed.xml"))
	require.Equal(t, 1, f.refreshCount("/feed-other.xml"))
	require.Equal(t, 0, f.refreshCount("/feed-other-plugin.xml"), "其它插件订阅不在本次范围刷新内")
	entry, err := env.entries.GetByID(ctx, f.entryID)
	require.NoError(t, err)
	require.True(t, entry.Read)
	require.True(t, entry.Starred)

	// 统计/按钮数量归零；重复点击幂等（第二次 converted=0，不重复写脱离记录、不重复刷新）。
	counts, err = env.svc.ManagedFeedCounts(ctx)
	require.NoError(t, err)
	require.Equal(t, 0, counts[convertPluginID])
	require.Equal(t, 1, counts["other-sync-source"])
	feedsBefore := f.count(`SELECT COUNT(*) FROM feeds`)
	resAgain, err := env.svc.ConvertAllManagedFeedsToLocal(ctx, convertPluginID)
	require.NoError(t, err)
	require.Equal(t, 0, resAgain.Converted)
	require.Empty(t, resAgain.FeedIDs)
	require.Equal(t, feedsBefore, f.count(`SELECT COUNT(*) FROM feeds`))
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM plugin_sync_detached_feeds WHERE feed_id = ?`, f.feedID))
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM plugin_sync_detached_feeds WHERE feed_id = ?`, f.otherFeed))
	time.Sleep(150 * time.Millisecond)
	require.Equal(t, 1, f.refreshCount("/feed.xml"))
	require.Equal(t, 1, f.refreshCount("/feed-other.xml"))
}

func TestSyncSource_ConvertAllManagedFeedsToLocal_NextPullDoesNotReattachOrDelete(t *testing.T) {
	f := newConvertFixture(t)
	ctx := context.Background()
	env := f.env

	res, err := env.svc.ConvertAllManagedFeedsToLocal(ctx, convertPluginID)
	require.NoError(t, err)
	require.Equal(t, 2, res.Converted)
	// 等两条本地刷新完成后再快照本地状态。
	require.Eventually(t, func() bool {
		entry, eerr := env.entries.GetByID(ctx, f.entryID)
		return eerr == nil && entry.Title != nil && *entry.Title == "本地刷新后的标题"
	}, 4*time.Second, 20*time.Millisecond)
	require.Eventually(t, func() bool {
		return f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ?`, f.otherFeed) == 1
	}, 4*time.Second, 20*time.Millisecond)

	beforeMain, err := env.feeds.GetByID(ctx, f.feedID)
	require.NoError(t, err)
	beforeOther, err := env.feeds.GetByID(ctx, f.otherFeed)
	require.NoError(t, err)
	mainEntries := f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ?`, f.feedID)
	otherEntries := f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ?`, f.otherFeed)

	pullWith := func(pull plugin.SyncPullResult) {
		env.plugin.setHandler(func(_ context.Context, _ plugin.SyncRequest) (plugin.SyncResponse, error) {
			return syncResp(pull), nil
		})
		_, err := env.svc.SyncIfConfigured(ctx)
		require.NoError(t, err)
	}
	assertLocal := func(expectedFeedCount int) {
		t.Helper()
		gotMain, gerr := env.feeds.GetByID(ctx, f.feedID)
		require.NoError(t, gerr)
		require.Equal(t, model.FeedSourceRSS, gotMain.SourceType)
		require.Empty(t, gotMain.SyncFields)
		require.Equal(t, beforeMain.URL, gotMain.URL)
		require.Equal(t, beforeMain.Title, gotMain.Title)
		gotOther, oerr := env.feeds.GetByID(ctx, f.otherFeed)
		require.NoError(t, oerr)
		require.Equal(t, model.FeedSourceRSS, gotOther.SourceType)
		require.Empty(t, gotOther.SyncFields)
		require.Equal(t, beforeOther.URL, gotOther.URL)
		require.Equal(t, beforeOther.Title, gotOther.Title)
		require.Equal(t, expectedFeedCount, f.count(`SELECT COUNT(*) FROM feeds`))
		require.Equal(t, 2, f.count(`SELECT COUNT(*) FROM plugin_sync_detached_feeds`))
		require.Equal(t, 0, f.count(`SELECT COUNT(*) FROM plugin_sync_feeds`))
		require.Equal(t, mainEntries, f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ?`, f.feedID))
		require.Equal(t, otherEntries, f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ?`, f.otherFeed))
	}

	// 1) 同 key + 同 URL 再次拉到（带标题/字段/文件夹变化与新条目）：全部忽略，不接管、不入库。
	pullWith(plugin.SyncPullResult{
		ReplaceFeeds: true,
		Feeds: []plugin.SyncFeed{
			{Key: "remote-1", URL: beforeMain.URL, Title: "远端改名-主", Folder: "远端新分类", Fields: map[string]string{"scraper_rules": "new"}},
			{Key: "remote-keep", URL: beforeOther.URL, Title: "远端改名-二", Folder: "远端新分类", Fields: map[string]string{"blocklist_rules": "new"}},
		},
		Entries: []plugin.SyncEntry{
			{Key: "new-entry-main", FeedKey: "remote-1", URL: beforeMain.URL + "/new", Title: "不应入库"},
			{Key: "new-entry-other", FeedKey: "remote-keep", URL: beforeOther.URL + "/new", Title: "不应入库"},
		},
		Done: true,
	})
	assertLocal(2)

	// 2) 同 URL 的新 remote key：不得接管已转换的本地订阅（按冲突跳过并给 warning）。
	pullWith(plugin.SyncPullResult{
		ReplaceFeeds: true,
		Feeds: []plugin.SyncFeed{
			{Key: "remote-new-key-main", URL: beforeMain.URL, Title: "同 URL 新 key"},
			{Key: "remote-new-key-other", URL: beforeOther.URL, Title: "同 URL 新 key"},
		},
		Done: true,
	})
	assertLocal(2)
	st, err := env.svc.Status(ctx)
	require.NoError(t, err)
	require.Contains(t, st.LastWarning, "已脱离同步源")

	// 3) 远端全部删除该插件订阅：已转换的本地订阅不得被删除。
	pullWith(plugin.SyncPullResult{ReplaceFeeds: true, Feeds: nil, Done: true})
	assertLocal(2)
	st, err = env.svc.Status(ctx)
	require.NoError(t, err)
	require.Equal(t, 0, st.PendingChanges)
}

func TestSyncSource_ConvertAllManagedFeedsToLocal_ConcurrentClicksIdempotent(t *testing.T) {
	f := newConvertFixture(t)
	ctx := context.Background()
	env := f.env

	type outcome struct {
		res service.ConvertAllToLocalResult
		err error
	}
	const callers = 5
	outcomes := make(chan outcome, callers)
	var wg sync.WaitGroup
	for i := 0; i < callers; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			res, err := env.svc.ConvertAllManagedFeedsToLocal(ctx, convertPluginID)
			outcomes <- outcome{res: res, err: err}
		}()
	}
	wg.Wait()
	close(outcomes)

	totalConverted := 0
	nonZero := 0
	for item := range outcomes {
		require.NoError(t, item.err)
		totalConverted += item.res.Converted
		if item.res.Converted > 0 {
			nonZero++
			require.Equal(t, 2, item.res.Converted)
		}
	}
	require.Equal(t, 2, totalConverted, "并发重复点击只能实际转换一次（幂等）")
	require.Equal(t, 1, nonZero, "只能有一次请求实际执行批量转换")
	require.Equal(t, 2, f.count(`SELECT COUNT(*) FROM plugin_sync_detached_feeds`))
	require.Equal(t, 0, f.count(`SELECT COUNT(*) FROM plugin_sync_feeds`))
	require.Eventually(t, func() bool {
		entry, err := env.entries.GetByID(ctx, f.entryID)
		return err == nil && entry.Title != nil && *entry.Title == "本地刷新后的标题"
	}, 4*time.Second, 20*time.Millisecond)
	require.Eventually(t, func() bool {
		return f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ?`, f.otherFeed) == 1
	}, 4*time.Second, 20*time.Millisecond)
	require.Equal(t, 1, f.refreshCount("/feed.xml"), "并发重复点击只触发一次范围刷新")
	require.Equal(t, 1, f.refreshCount("/feed-other.xml"))
}

func TestSyncSource_ConvertAllManagedFeedsToLocal_WaitsForSyncAndBlocksNewSync(t *testing.T) {
	f := newConvertFixture(t)
	ctx := context.Background()
	env := f.env

	entered := make(chan struct{})
	release := make(chan struct{})
	var pulled atomic.Int32
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		if req.Op == plugin.SyncOpPull && pulled.Add(1) == 1 {
			close(entered)
			<-release
		}
		return syncResp(plugin.SyncPullResult{
			ReplaceFeeds: true,
			Feeds: []plugin.SyncFeed{
				{Key: "remote-1", URL: f.feedURL, Title: "同步中标题"},
				{Key: "remote-keep", URL: f.otherFeedURL(), Title: "仍在托管"},
			},
			Done: true,
		}), nil
	})

	started, err := env.svc.TriggerSync(ctx)
	require.NoError(t, err)
	require.True(t, started)
	select {
	case <-entered:
	case <-time.After(2 * time.Second):
		t.Fatal("同步未进入 pull")
	}

	batchDone := make(chan error, 1)
	go func() {
		_, cerr := env.svc.ConvertAllManagedFeedsToLocal(ctx, convertPluginID)
		batchDone <- cerr
	}()

	select {
	case cerr := <-batchDone:
		t.Fatalf("同步运行中批量转换不应提前完成: %v", cerr)
	case <-time.After(150 * time.Millisecond):
	}
	got, err := env.feeds.GetByID(ctx, f.feedID)
	require.NoError(t, err)
	require.Equal(t, model.FeedSourcePlugin, got.SourceType)
	startedAgain, err := env.svc.TriggerSync(ctx)
	require.NoError(t, err)
	require.False(t, startedAgain, "批量转换期间不得启动新同步")

	close(release)
	select {
	case cerr := <-batchDone:
		require.NoError(t, cerr)
	case <-time.After(3 * time.Second):
		t.Fatal("同步结束后批量转换未完成")
	}
	for _, feedID := range []int64{f.feedID, f.otherFeed} {
		got, err := env.feeds.GetByID(ctx, feedID)
		require.NoError(t, err)
		require.Equal(t, model.FeedSourceRSS, got.SourceType)
		require.Empty(t, got.SyncFields)
	}
	// 转换/批量本身不发出任何远端写操作（没有 delete/unsubscribe）。
	env.plugin.mu.Lock()
	for _, req := range env.plugin.requests {
		require.NotEqual(t, plugin.SyncOpFeedDelete, req.Op, "转换不得取消远端订阅")
	}
	env.plugin.mu.Unlock()
	require.Eventually(t, func() bool {
		entry, err := env.entries.GetByID(ctx, f.entryID)
		return err == nil && entry.Title != nil && *entry.Title == "本地刷新后的标题"
	}, 4*time.Second, 20*time.Millisecond)
	require.Eventually(t, func() bool {
		return f.count(`SELECT COUNT(*) FROM entries WHERE feed_id = ?`, f.otherFeed) == 1
	}, 4*time.Second, 20*time.Millisecond)
}

// otherFeedURL 返回 fixture 第二个托管订阅的本地 RSS 地址（供并发同步测试的远端 pull 使用）。
func (f *convertFixture) otherFeedURL() string {
	return f.server.URL + "/feed-other.xml"
}

func TestSyncSource_ConvertAllManagedFeedsToLocal_RollsBackOnPartialFailure(t *testing.T) {
	f := newConvertFixture(t)
	ctx := context.Background()
	env := f.env

	// 模拟部分失败：f.otherFeed 的映射还在，但 feed 已被外部改成 rss（脏状态）。
	// 批量按 feed_id 升序处理，先处理合法的 f.feedID，再在 f.otherFeed 失败 —— 必须整体回滚。
	_, err := env.db.ExecContext(ctx, `UPDATE feeds SET source_type = ? WHERE id = ?`, model.FeedSourceRSS, f.otherFeed)
	require.NoError(t, err)
	env.plugin.mu.Lock()
	env.plugin.requests = nil
	env.plugin.mu.Unlock()

	res, err := env.svc.ConvertAllManagedFeedsToLocal(ctx, convertPluginID)
	require.ErrorIs(t, err, service.ErrFeedNotManaged)
	require.Equal(t, 0, res.Converted)
	require.Empty(t, res.FeedIDs)

	// 合法订阅也未被部分转换：仍为插件托管、规则/映射/条目映射/outbox 全保留，且无脱离记录。
	got, gerr := env.feeds.GetByID(ctx, f.feedID)
	require.NoError(t, gerr)
	require.Equal(t, model.FeedSourcePlugin, got.SourceType)
	require.Len(t, got.SyncFields, 4)
	require.Equal(t, f.folderID, *got.FolderID)
	link, lerr := env.syncRepo.GetFeedLinkByFeedID(ctx, f.feedID)
	require.NoError(t, lerr)
	require.NotNil(t, link)
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM plugin_sync_entries WHERE feed_id = ?`, f.feedID))
	require.Equal(t, 1, f.count(`SELECT COUNT(*) FROM plugin_sync_outbox WHERE entry_id = ?`, f.entryID))
	require.Equal(t, 0, f.count(`SELECT COUNT(*) FROM plugin_sync_detached_feeds`))
	// 未触发本地刷新（事务失败不产生副作用）。
	time.Sleep(150 * time.Millisecond)
	require.Equal(t, 0, f.refreshCount("/feed.xml"))
	require.Equal(t, 0, f.refreshCount("/feed-other.xml"))
}

func TestSyncSource_ConvertAllManagedFeedsToLocal_ZeroAndInvalidPlugin(t *testing.T) {
	f := newConvertFixture(t)
	ctx := context.Background()
	env := f.env

	// 没有任何托管订阅的插件：成功返回 0（N=0 幂等），不触及其它插件/本地订阅。
	res, err := env.svc.ConvertAllManagedFeedsToLocal(ctx, "fresh-sync-source")
	require.NoError(t, err)
	require.Equal(t, "fresh-sync-source", res.PluginID)
	require.Equal(t, 0, res.Converted)
	require.Empty(t, res.FeedIDs)
	link, lerr := env.syncRepo.GetFeedLinkByFeedID(ctx, f.feedID)
	require.NoError(t, lerr)
	require.NotNil(t, link)
	time.Sleep(100 * time.Millisecond)
	require.Equal(t, 0, f.refreshCount("/feed.xml"))

	// 非法插件 id 拒绝（400）。
	_, err = env.svc.ConvertAllManagedFeedsToLocal(ctx, "   ")
	require.ErrorIs(t, err, service.ErrInvalid)

	// 空 slug 不干扰。
	counts, err := env.svc.ManagedFeedCounts(ctx)
	require.NoError(t, err)
	require.Equal(t, 2, counts[convertPluginID])
}
