package service_test

import (
	"context"
	"sort"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/plugin"
	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/service"
)

// 先拉一轮建订阅，返回 feedID。
func seedSyncFeedOnly(t *testing.T, env *syncTestEnv) int64 {
	t.Helper()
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
	return feed.ID
}

func newSyncEntryService(env *syncTestEnv) service.EntryService {
	return service.NewEntryService(env.entries, env.feeds, env.folders, nil).WithSyncSourceOutbox(env.svc)
}

// 同 URL 两个远端 key 收养到同一本地 entry，全部建映射；聚合 read=all、star=any 稳定。
func TestSyncSource_MultiAliasSameEntryAggregate(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()
	feedID := seedSyncFeedOnly(t, env)

	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c2", Done: true, Entries: []plugin.SyncEntry{
			{Key: "r1", FeedKey: "f1", URL: "https://example.com/1", Title: "One", Read: false, Starred: true},
			{Key: "r2", FeedKey: "f1", URL: "https://example.com/1", Title: "One", Read: true, Starred: false},
		}}), nil
	})
	_, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)

	// 找到同一本地 entry 的全部别名。
	all, err := env.syncRepo.ListEntryLinks(ctx, syncTestPluginID)
	require.NoError(t, err)
	require.Len(t, all, 2)
	entryID := all[0].EntryID
	require.Equal(t, entryID, all[1].EntryID)

	entry, err := env.entries.GetByID(ctx, entryID)
	require.NoError(t, err)
	// 读：任一未读即未读；星标：任一星标即星标。
	require.False(t, entry.Read)
	require.True(t, entry.Starred)

	// 同 URL 只落一条本地条目。
	list, err := env.entries.List(ctx, repository.EntryListFilter{FeedID: &feedID, IncludeMuted: true, IncludeFolded: true})
	require.NoError(t, err)
	require.Len(t, list, 1)

	// 再拉一轮（增量）：已有别名状态不丢，聚合结果不抖动。
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c3", Done: true, Entries: []plugin.SyncEntry{
			{Key: "r1", FeedKey: "f1", URL: "https://example.com/1", Title: "One", Read: false, Starred: true},
			{Key: "r2", FeedKey: "f1", URL: "https://example.com/1", Title: "One", Read: true, Starred: false},
		}}), nil
	})
	_, err = env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	entry, err = env.entries.GetByID(ctx, entryID)
	require.NoError(t, err)
	require.False(t, entry.Read)
	require.True(t, entry.Starred)
}

// outbox 扇出到全部别名：全部接受后父行删除，映射远端状态更新。
func TestSyncSource_OutboxFanoutAllAliases(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()
	feedID := seedSyncFeedOnly(t, env)

	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c2", Done: true, Entries: []plugin.SyncEntry{
			{Key: "a1", FeedKey: "f1", URL: "https://example.com/1", Title: "One"},
		}}), nil
	})
	_, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	link1, err := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "a1")
	require.NoError(t, err)
	require.NotNil(t, link1)

	// 手工补第二个别名（模拟多对一收养）。
	require.NoError(t, env.syncRepo.UpsertEntryLink(ctx, syncTestPluginID, "a2", link1.EntryID, feedID, false, false, time.Now().UTC().Format(time.RFC3339)))

	entrySvc := newSyncEntryService(env)
	require.NoError(t, entrySvc.MarkAsRead(ctx, link1.EntryID, true))

	var pushed []plugin.SyncChange
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		pushed = append(pushed, req.Changes...)
		return plugin.SyncResponse{Op: plugin.SyncOpPush, Push: &plugin.SyncPushResult{Accepted: req.Changes}}, nil
	})
	require.NoError(t, env.svc.FlushOutbox(ctx, syncTestPluginID))

	require.Len(t, pushed, 2)
	keys := []string{pushed[0].EntryKey, pushed[1].EntryKey}
	sort.Strings(keys)
	require.Equal(t, []string{"a1", "a2"}, keys)

	items, err := env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Empty(t, items)
	for _, key := range []string{"a1", "a2"} {
		l, err := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, key)
		require.NoError(t, err)
		require.True(t, l.RemoteRead)
	}
}

// 部分别名失败：父 outbox 保留、失败别名映射不动、接受别名状态更新；重试重新扇出，全部收敛后删除。
func TestSyncSource_OutboxPartialFailureRetainsParent(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()
	feedID := seedSyncFeedOnly(t, env)

	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c2", Done: true, Entries: []plugin.SyncEntry{
			{Key: "a1", FeedKey: "f1", URL: "https://example.com/1", Title: "One"},
		}}), nil
	})
	_, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	link1, err := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "a1")
	require.NoError(t, err)
	require.NotNil(t, link1)
	require.NoError(t, env.syncRepo.UpsertEntryLink(ctx, syncTestPluginID, "a2", link1.EntryID, feedID, false, false, time.Now().UTC().Format(time.RFC3339)))

	entrySvc := newSyncEntryService(env)
	require.NoError(t, entrySvc.MarkAsRead(ctx, link1.EntryID, true))

	// 第一轮：a1 接受，a2 普通失败。
	var round1 []plugin.SyncChange
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		round1 = append(round1, req.Changes...)
		return plugin.SyncResponse{Op: plugin.SyncOpPush, Push: &plugin.SyncPushResult{
			Accepted: []plugin.SyncChange{{EntryKey: "a1", Action: plugin.SyncActionRead}},
			Failed:   []plugin.SyncPushFailure{{EntryKey: "a2", Action: plugin.SyncActionRead, Error: "nope", Retryable: false}},
		}}, nil
	})
	require.NoError(t, env.svc.FlushOutbox(ctx, syncTestPluginID))

	items, err := env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Len(t, items, 1, "还有未收敛别名，父行保留")
	require.Equal(t, 1, items[0].Attempts)

	// 两个别名映射都还在；a1 远端状态已更新，a2 保持。
	l1, _ := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "a1")
	require.True(t, l1.RemoteRead)
	l2, _ := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "a2")
	require.NotNil(t, l2)
	require.False(t, l2.RemoteRead)

	// 第二轮重试：重新扇出全部现存别名，这次全部接受 → 父行删除。
	var round2 []plugin.SyncChange
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		round2 = append(round2, req.Changes...)
		return plugin.SyncResponse{Op: plugin.SyncOpPush, Push: &plugin.SyncPushResult{Accepted: req.Changes}}, nil
	})
	require.NoError(t, env.svc.FlushOutbox(ctx, syncTestPluginID))
	items, err = env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Empty(t, items)
	require.Len(t, round2, 2)
	_ = round1
}

// 新别名加入既有映射的本地 entry：保留本地状态；聚合与本地不一致的维度入队本地状态 outbox 扇出自愈。
func TestSyncSource_NewAliasPreservesLocalStateAndSelfHeals(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()
	seedSyncFeedOnly(t, env)

	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c2", Done: true, Entries: []plugin.SyncEntry{
			{Key: "a1", FeedKey: "f1", URL: "https://example.com/1", Title: "One"},
		}}), nil
	})
	_, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	link1, err := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "a1")
	require.NoError(t, err)
	require.NotNil(t, link1)

	// 本地置已读 + 星标（用户意图），映射远端状态保持未读未星标。
	require.NoError(t, env.entries.UpdateReadStatus(ctx, link1.EntryID, true))
	require.NoError(t, env.entries.UpdateStarredStatus(ctx, link1.EntryID, true))

	// 第二轮：既有别名 a1 远端未读未星标；新别名 a2 同 URL 也未读未星标。
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c3", Done: true, Entries: []plugin.SyncEntry{
			{Key: "a1", FeedKey: "f1", URL: "https://example.com/1", Title: "One", Read: false, Starred: false},
			{Key: "a2", FeedKey: "f1", URL: "https://example.com/1", Title: "One", Read: false, Starred: false},
		}}), nil
	})
	_, err = env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)

	// 本地状态保留：不被新别名的远端未读/未星标覆盖。
	entry, err := env.entries.GetByID(ctx, link1.EntryID)
	require.NoError(t, err)
	require.True(t, entry.Read)
	require.True(t, entry.Starred)

	// 不一致维度入队本地状态 outbox（read + star），待 flush 扇出到全部别名收敛。
	items, err := env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Len(t, items, 2)
	actions := map[string]bool{}
	for _, it := range items {
		actions[it.Action] = true
	}
	require.True(t, actions[plugin.SyncActionRead])
	require.True(t, actions[plugin.SyncActionStar])

	// flush 把 read/star 扇出到两个别名并被接受，父行清空。
	var pushed []plugin.SyncChange
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		pushed = append(pushed, req.Changes...)
		return plugin.SyncResponse{Op: plugin.SyncOpPush, Push: &plugin.SyncPushResult{Accepted: req.Changes}}, nil
	})
	require.NoError(t, env.svc.FlushOutbox(ctx, syncTestPluginID))
	items, err = env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Empty(t, items)
	require.Len(t, pushed, 4, "两个别名 × 两个维度")
}

// 远端 404（not_found）：删除该别名映射并视为收敛；其它别名继续；接受 + 404 后父行清理。
func TestSyncSource_NotFoundFailureClearsAlias(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()
	feedID := seedSyncFeedOnly(t, env)

	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{NextCursor: "c2", Done: true, Entries: []plugin.SyncEntry{
			{Key: "a1", FeedKey: "f1", URL: "https://example.com/1", Title: "One"},
		}}), nil
	})
	_, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	link1, err := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "a1")
	require.NoError(t, err)
	require.NotNil(t, link1)
	require.NoError(t, env.syncRepo.UpsertEntryLink(ctx, syncTestPluginID, "a2", link1.EntryID, feedID, false, false, time.Now().UTC().Format(time.RFC3339)))

	entrySvc := newSyncEntryService(env)
	require.NoError(t, entrySvc.MarkAsRead(ctx, link1.EntryID, true))

	// a1 接受；a2 回报 not_found → 删除 a2 映射；a1 接受 + a2 404 视为全部收敛，父行删除。
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return plugin.SyncResponse{Op: plugin.SyncOpPush, Push: &plugin.SyncPushResult{
			Accepted: []plugin.SyncChange{{EntryKey: "a1", Action: plugin.SyncActionRead}},
			Failed: []plugin.SyncPushFailure{{
				EntryKey: "a2", Action: plugin.SyncActionRead, Error: "not found",
				Retryable: false, Code: plugin.SyncErrorCodeNotFound,
			}},
		}}, nil
	})
	require.NoError(t, env.svc.FlushOutbox(ctx, syncTestPluginID))

	items, err := env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Empty(t, items)

	l1, _ := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "a1")
	require.NotNil(t, l1)
	l2, _ := env.syncRepo.GetEntryLink(ctx, syncTestPluginID, "a2")
	require.Nil(t, l2, "not_found 别名映射已清理")
}
