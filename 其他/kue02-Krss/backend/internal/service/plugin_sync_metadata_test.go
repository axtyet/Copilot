package service_test

import (
	"context"
	"encoding/json"
	"errors"
	"sync"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/service"
)

func feedsResp(feeds []plugin.SyncFeed) plugin.SyncResponse {
	return plugin.SyncResponse{Op: plugin.SyncOpFeeds, Feeds: &plugin.SyncFeedsResult{Feeds: feeds}}
}

// 轻量 op=feeds：只返回订阅元数据时走 reconcileFeeds 更新 7 个规则字段/标题/文件夹，
// 不拉条目/不推进游标/不写 entry 映射/不 flush outbox，也不动整轮同步主状态。
func TestSyncSource_FeedsLightSync_UpdatesMetadataOnly(t *testing.T) {
	env := newSyncTestEnv(t, nil, service.WithSyncSourceFeedsCooldown(0))
	ctx := context.Background()

	oldFields := map[string]string{
		"scraper_rules":            "old",
		"blocklist_rules":          "",
		"keeplist_rules":           "",
		"rewrite_rules":            "",
		"block_filter_entry_rules": "",
		"keep_filter_entry_rules":  "",
		"urlrewrite_rules":         "",
	}
	feedID := seedSyncFeed(t, env.db, model.Feed{
		Title:      "Old Title",
		URL:        "https://example.com/f1.xml",
		SourceType: model.FeedSourcePlugin,
		SyncFields: oldFields,
	})
	require.NoError(t, env.syncRepo.UpsertFeedLink(ctx, syncTestPluginID, "f1", feedID, "2026-01-01T00:00:00Z"))

	// 预置主同步状态：轻量同步后除 updated_at 外主字段与游标必须原样保留。
	baseState := repository.PluginSyncState{
		PluginID:      syncTestPluginID,
		Cursor:        "cursor-keep",
		LastSyncAt:    "2026-01-02T03:04:05Z",
		LastAttemptAt: "2026-01-02T03:04:00Z",
		LastError:     "old main error",
		LastWarning:   "old main warning",
		UpdatedAt:     "2026-01-02T03:04:05Z",
	}
	require.NoError(t, env.syncRepo.SaveState(ctx, baseState))

	// 预置一条 entry 映射 + outbox：轻量同步不得新增条目映射，也不得 push outbox。
	_, err := env.db.ExecContext(ctx, `INSERT INTO entries (id, feed_id, hash, title, url, created_at, updated_at, read, starred) VALUES (901, ?, 'h901', 'Existing', 'https://example.com/e901', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z', 0, 0)`, feedID)
	require.NoError(t, err)
	require.NoError(t, env.syncRepo.UpsertEntryLink(ctx, syncTestPluginID, "e901", 901, feedID, false, false, "2026-01-01T00:00:00Z"))
	ok, err := env.syncRepo.EnqueueOutbox(ctx, syncTestPluginID, 901, "read", "2026-01-01T00:00:00Z")
	require.NoError(t, err)
	require.True(t, ok)

	newFields := map[string]string{
		"scraper_rules":            "scraper-new",
		"blocklist_rules":          "blocklist-new",
		"keeplist_rules":           "keeplist-new",
		"rewrite_rules":            "rewrite-new",
		"block_filter_entry_rules": "EntryTitle='123'",
		"keep_filter_entry_rules":  "EntryTitle='keep'",
		"urlrewrite_rules":         `rewrite("a"|"b")`,
	}
	var mu sync.Mutex
	var ops []string
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		mu.Lock()
		ops = append(ops, req.Op)
		mu.Unlock()
		if req.Op != plugin.SyncOpFeeds {
			return plugin.SyncResponse{}, errors.New("unexpected op: " + req.Op)
		}
		return feedsResp([]plugin.SyncFeed{{
			Key:         "f1",
			URL:         "https://example.com/f1.xml",
			Title:       "New Title",
			Folder:      "Tech",
			Description: "New Desc",
			Fields:      newFields,
		}}), nil
	})

	res, err := env.svc.SyncFeedsNow(ctx)
	require.NoError(t, err)
	require.True(t, res.Synced)
	require.NotEmpty(t, res.LastFeedsSyncAt)
	require.Empty(t, res.Reason)

	// 只调过 feeds，没有 pull/push。
	mu.Lock()
	require.Equal(t, []string{plugin.SyncOpFeeds}, ops)
	mu.Unlock()

	updated, err := env.feeds.GetByID(ctx, feedID)
	require.NoError(t, err)
	require.Equal(t, "New Title", updated.Title)
	require.Equal(t, newFields, updated.SyncFields)
	require.NotNil(t, updated.FolderID)
	folder, err := env.folders.FindByName(ctx, "Tech", nil)
	require.NoError(t, err)
	require.Equal(t, folder.ID, *updated.FolderID)

	// 游标/主状态不变；独立 lastFeedsSyncAt 更新、lastFeedsError 清空。
	state, err := env.syncRepo.GetState(ctx, syncTestPluginID)
	require.NoError(t, err)
	require.Equal(t, baseState.Cursor, state.Cursor)
	require.Equal(t, baseState.LastSyncAt, state.LastSyncAt)
	require.Equal(t, baseState.LastAttemptAt, state.LastAttemptAt)
	require.Equal(t, baseState.LastError, state.LastError)
	require.Equal(t, baseState.LastWarning, state.LastWarning)
	require.NotEmpty(t, state.LastFeedsSyncAt)
	require.Empty(t, state.LastFeedsError)

	// 没有新增 entry 映射；已有映射与 outbox 原样保留。
	links, err := env.syncRepo.ListEntryLinks(ctx, syncTestPluginID)
	require.NoError(t, err)
	require.Len(t, links, 1)
	require.Equal(t, "e901", links[0].RemoteEntryKey)
	outbox, err := env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Len(t, outbox, 1)
	var entryCount int
	require.NoError(t, env.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM entries WHERE feed_id = ?`, feedID).Scan(&entryCount))
	require.Equal(t, 1, entryCount)
}

// 失败/异常响应只写独立 lastFeedsError，不覆盖整轮同步 success/lastError/cursor/游标，且不误删本地。
func TestSyncSource_FeedsLightSync_ErrorDoesNotPolluteMainState(t *testing.T) {
	for _, tc := range []struct {
		name string
		resp func() (plugin.SyncResponse, error)
	}{
		{
			name: "plugin error",
			resp: func() (plugin.SyncResponse, error) { return plugin.SyncResponse{}, errors.New("upstream 500") },
		},
		{
			name: "missing feeds result",
			resp: func() (plugin.SyncResponse, error) {
				return plugin.SyncResponse{Op: plugin.SyncOpFeeds}, nil
			},
		},
		{
			name: "null feeds array",
			resp: func() (plugin.SyncResponse, error) {
				return plugin.SyncResponse{Op: plugin.SyncOpFeeds, Feeds: &plugin.SyncFeedsResult{Feeds: nil}}, nil
			},
		},
		{
			name: "structured sync error",
			resp: func() (plugin.SyncResponse, error) {
				return plugin.SyncResponse{Op: plugin.SyncOpFeeds, Error: &plugin.SyncError{Code: plugin.SyncErrorCodeUpstream, Message: "bad list"}}, nil
			},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			env := newSyncTestEnv(t, nil, service.WithSyncSourceFeedsCooldown(0))
			ctx := context.Background()
			feedID := seedSyncFeed(t, env.db, model.Feed{
				Title:      "Keep Me",
				URL:        "https://example.com/keep.xml",
				SourceType: model.FeedSourcePlugin,
			})
			rawFields, err := json.Marshal(map[string]string{"rewrite_rules": "keep"})
			require.NoError(t, err)
			_, err = env.db.ExecContext(ctx, `UPDATE feeds SET sync_fields = ? WHERE id = ?`, string(rawFields), feedID)
			require.NoError(t, err)
			require.NoError(t, env.syncRepo.UpsertFeedLink(ctx, syncTestPluginID, "f1", feedID, "2026-01-01T00:00:00Z"))
			base := repository.PluginSyncState{
				PluginID:      syncTestPluginID,
				Cursor:        "c-keep",
				LastSyncAt:    "2026-01-02T00:00:00Z",
				LastAttemptAt: "2026-01-02T00:00:00Z",
				LastError:     "",
				LastWarning:   "w-keep",
				UpdatedAt:     "2026-01-02T00:00:00Z",
			}
			require.NoError(t, env.syncRepo.SaveState(ctx, base))
			env.plugin.setHandler(func(context.Context, plugin.SyncRequest) (plugin.SyncResponse, error) {
				return tc.resp()
			})

			res, err := env.svc.SyncFeedsNow(ctx)
			require.NoError(t, err)
			require.False(t, res.Synced)
			require.Equal(t, "error", res.Reason)

			// 本地订阅与映射未被误删/改动。
			feed, err := env.feeds.GetByID(ctx, feedID)
			require.NoError(t, err)
			require.Equal(t, "Keep Me", feed.Title)
			require.Equal(t, map[string]string{"rewrite_rules": "keep"}, feed.SyncFields)
			link, err := env.syncRepo.GetFeedLink(ctx, syncTestPluginID, "f1")
			require.NoError(t, err)
			require.NotNil(t, link)

			state, err := env.syncRepo.GetState(ctx, syncTestPluginID)
			require.NoError(t, err)
			require.Equal(t, base.Cursor, state.Cursor)
			require.Equal(t, base.LastSyncAt, state.LastSyncAt)
			require.Equal(t, base.LastAttemptAt, state.LastAttemptAt)
			require.Equal(t, base.LastError, state.LastError)
			require.Equal(t, base.LastWarning, state.LastWarning)
			require.Empty(t, state.LastFeedsSyncAt)
			require.NotEmpty(t, state.LastFeedsError)

			// Status 暴露独立错误，主 lastError 仍为空。
			st, err := env.svc.Status(ctx)
			require.NoError(t, err)
			require.Empty(t, st.LastError)
			require.Equal(t, "2026-01-02T00:00:00Z", st.LastSyncAt)
			require.Empty(t, st.LastFeedsSyncAt)
			require.NotEmpty(t, st.LastFeedsError)
		})
	}
}

// 未声明 sync.metadataSync 的旧插件自动回退跳过，不报错、不调用轻量 op、不影响整轮同步。
func TestSyncSource_FeedsLightSync_UnsupportedCapabilitySkipped(t *testing.T) {
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(fakeRegistrySyncPlugin{id: syncTestPluginID, label: "Old Source", capability: true, withProvider: true}))
	env := newSyncTestEnvReg(t, reg, nil, service.WithSyncSourceFeedsCooldown(0))
	ctx := context.Background()
	var ops []string
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		ops = append(ops, req.Op)
		return syncResp(plugin.SyncPullResult{NextCursor: "c1", Done: true, ReplaceFeeds: true, Feeds: []plugin.SyncFeed{{
			Key: "f1", URL: "https://example.com/old.xml", Title: "Old",
		}}}), nil
	})

	res, err := env.svc.SyncFeedsNow(ctx)
	require.NoError(t, err)
	require.False(t, res.Synced)
	require.Equal(t, "unsupported", res.Reason)
	require.Empty(t, ops)

	autoRes, err := env.svc.SyncFeedsIfConfigured(ctx)
	require.NoError(t, err)
	require.False(t, autoRes.Synced)
	require.Equal(t, "unsupported", autoRes.Reason)
	require.Empty(t, ops)

	// 整轮同步照常工作。
	_, err = env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	require.Equal(t, []string{plugin.SyncOpPull}, ops)
	feed, err := env.feeds.FindByURL(ctx, "https://example.com/old.xml")
	require.NoError(t, err)
	require.Equal(t, "Old", feed.Title)
}

// cooldown 去重 + 单飞（并发按需请求加入进行中的那一次，不重复调用插件）。
func TestSyncSource_FeedsLightSync_CooldownAndSingleFlight(t *testing.T) {
	env := newSyncTestEnv(t, nil, service.WithSyncSourceFeedsCooldown(150*time.Millisecond))
	ctx := context.Background()
	var calls int
	var mu sync.Mutex
	entered := make(chan struct{}, 1)
	release := make(chan struct{})
	blockFirst := true
	env.plugin.setHandler(func(_ context.Context, _ plugin.SyncRequest) (plugin.SyncResponse, error) {
		mu.Lock()
		calls++
		call := calls
		mu.Unlock()
		if call == 1 && blockFirst {
			entered <- struct{}{}
			<-release
		}
		return feedsResp([]plugin.SyncFeed{}), nil
	})

	var wg sync.WaitGroup
	wg.Add(1)
	var first service.FeedsSyncResult
	var firstErr error
	go func() {
		defer wg.Done()
		first, firstErr = env.svc.SyncFeedsNow(ctx)
	}()
	<-entered

	// 并发按需调用：加入正在跑的那一次，不额外调用插件；释放后两者都成功。
	joinDone := make(chan service.FeedsSyncResult, 1)
	go func() {
		r, err := env.svc.SyncFeedsNow(context.Background())
		if err == nil {
			joinDone <- r
		}
	}()
	select {
	case <-joinDone:
		t.Fatal("second call must wait for in-flight light sync instead of returning immediately")
	case <-time.After(40 * time.Millisecond):
	}
	close(release)
	wg.Wait()
	joined := <-joinDone
	require.NoError(t, firstErr)
	require.True(t, first.Synced)
	require.True(t, joined.Synced)
	require.Equal(t, "joined", joined.Reason)
	mu.Lock()
	require.Equal(t, 1, calls)
	mu.Unlock()

	// cooldown 内立即再调：跳过，不调用插件。
	cooled, err := env.svc.SyncFeedsNow(ctx)
	require.NoError(t, err)
	require.False(t, cooled.Synced)
	require.Equal(t, "cooldown", cooled.Reason)
	mu.Lock()
	require.Equal(t, 1, calls)
	mu.Unlock()

	// 超过 cooldown 后可再次执行。
	time.Sleep(180 * time.Millisecond)
	after, err := env.svc.SyncFeedsNow(ctx)
	require.NoError(t, err)
	require.True(t, after.Synced)
	mu.Lock()
	require.Equal(t, 2, calls)
	mu.Unlock()
}

// 与整轮同步互斥：整轮同步中轻量按需直接跳过不阻塞；轻量同步中整轮触发返回 started=false。
func TestSyncSource_FeedsLightSync_MutuallyExclusiveWithFullSync(t *testing.T) {
	t.Run("full sync running skips light sync", func(t *testing.T) {
		env := newSyncTestEnv(t, nil, service.WithSyncSourceFeedsCooldown(0))
		ctx := context.Background()
		entered := make(chan struct{}, 1)
		release := make(chan struct{})
		var ops []string
		var mu sync.Mutex
		env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
			mu.Lock()
			ops = append(ops, req.Op)
			mu.Unlock()
			if req.Op == plugin.SyncOpPull {
				entered <- struct{}{}
				<-release
				return syncResp(plugin.SyncPullResult{NextCursor: "c1", Done: true, ReplaceFeeds: true, Feeds: []plugin.SyncFeed{}}), nil
			}
			return feedsResp([]plugin.SyncFeed{}), nil
		})
		started, err := env.svc.TriggerSync(ctx)
		require.NoError(t, err)
		require.True(t, started)
		<-entered

		start := time.Now()
		res, err := env.svc.SyncFeedsNow(ctx)
		require.NoError(t, err)
		require.Less(t, time.Since(start), 500*time.Millisecond, "light sync must not block on full sync")
		require.False(t, res.Synced)
		require.Equal(t, "busy", res.Reason)
		mu.Lock()
		require.Equal(t, []string{plugin.SyncOpPull}, ops)
		mu.Unlock()

		close(release)
		require.Eventually(t, func() bool { return !env.svc.IsSyncing() }, time.Second, 10*time.Millisecond)
	})

	t.Run("light sync running blocks full trigger", func(t *testing.T) {
		env := newSyncTestEnv(t, nil, service.WithSyncSourceFeedsCooldown(0))
		ctx := context.Background()
		feedID := seedSyncFeed(t, env.db, model.Feed{Title: "F", URL: "https://example.com/c.xml", SourceType: model.FeedSourcePlugin})
		require.NoError(t, env.syncRepo.UpsertFeedLink(ctx, syncTestPluginID, "fc", feedID, "2026-01-01T00:00:00Z"))
		entered := make(chan struct{}, 1)
		release := make(chan struct{})
		var ops []string
		var mu sync.Mutex
		env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
			mu.Lock()
			ops = append(ops, req.Op)
			mu.Unlock()
			if req.Op == plugin.SyncOpFeeds {
				entered <- struct{}{}
				<-release
			}
			return feedsResp([]plugin.SyncFeed{{Key: "fc", URL: "https://example.com/c.xml", Title: "F"}}), nil
		})
		done := make(chan service.FeedsSyncResult, 1)
		go func() {
			r, _ := env.svc.SyncFeedsNow(ctx)
			done <- r
		}()
		<-entered

		started, err := env.svc.TriggerSync(ctx)
		require.NoError(t, err)
		require.False(t, started, "full sync must not start while light metadata sync is running")

		// 转换也互斥：轻量同步未结束时转换等待（不并发执行）；释放后转换成功。
		convertDone := make(chan error, 1)
		go func() {
			_, cerr := env.svc.ConvertFeedToLocal(ctx, feedID)
			convertDone <- cerr
		}()
		select {
		case <-convertDone:
			t.Fatal("conversion must wait for in-flight light metadata sync")
		case <-time.After(40 * time.Millisecond):
		}

		close(release)
		res := <-done
		require.True(t, res.Synced)
		require.NoError(t, <-convertDone)
		mu.Lock()
		require.Equal(t, []string{plugin.SyncOpFeeds}, ops)
		mu.Unlock()
	})
}

// detached exclusion 跳过不复活；URL 冲突（MCP/其它插件托管）不接管。
func TestSyncSource_FeedsLightSync_DetachedSkippedAndURLConflictSkipped(t *testing.T) {
	env := newSyncTestEnv(t, nil, service.WithSyncSourceFeedsCooldown(0))
	ctx := context.Background()

	detachedID := seedSyncFeed(t, env.db, model.Feed{Title: "Detached Old", URL: "https://example.com/detached.xml", SourceType: model.FeedSourcePlugin})
	require.NoError(t, env.syncRepo.UpsertFeedLink(ctx, syncTestPluginID, "f-detached", detachedID, "2026-01-01T00:00:00Z"))
	require.NoError(t, env.syncRepo.DetachFeedToLocal(ctx, syncTestPluginID, detachedID, "2026-01-02T00:00:00Z"))

	mcpID := seedSyncFeed(t, env.db, model.Feed{Title: "MCP Local", URL: "https://example.com/mcp.xml", SourceType: model.FeedSourceMCP})

	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		require.Equal(t, plugin.SyncOpFeeds, req.Op)
		return feedsResp([]plugin.SyncFeed{
			{Key: "f-detached", URL: "https://example.com/detached-new.xml", Title: "Detached New", Fields: map[string]string{"rewrite_rules": "x"}},
			{Key: "f-mcp", URL: "https://example.com/mcp.xml", Title: "MCP Remote"},
		}), nil
	})
	res, err := env.svc.SyncFeedsNow(ctx)
	require.NoError(t, err)
	require.True(t, res.Synced)

	// detached：本地订阅不复活、不改回 plugin、字段不再被同步覆盖、不重建映射。
	detached, err := env.feeds.GetByID(ctx, detachedID)
	require.NoError(t, err)
	require.Equal(t, model.FeedSourceRSS, detached.SourceType)
	require.Equal(t, "Detached Old", detached.Title)
	require.Empty(t, detached.SyncFields)
	link, err := env.syncRepo.GetFeedLink(ctx, syncTestPluginID, "f-detached")
	require.NoError(t, err)
	require.Nil(t, link)

	// URL 冲突的 MCP 订阅不被接管、不写映射、不改标题。
	mcp, err := env.feeds.GetByID(ctx, mcpID)
	require.NoError(t, err)
	require.Equal(t, model.FeedSourceMCP, mcp.SourceType)
	require.Equal(t, "MCP Local", mcp.Title)
	mcpLink, err := env.syncRepo.GetFeedLink(ctx, syncTestPluginID, "f-mcp")
	require.NoError(t, err)
	require.Nil(t, mcpLink)
}
