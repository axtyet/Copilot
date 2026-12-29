package service_test

import (
	"context"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/plugin"
	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
)

// 准备一条已映射到同步源的条目（拉一轮 f1/e1），返回本地 entry id。
func seedSyncedEntry(t *testing.T, env *syncTestEnv) int64 {
	t.Helper()
	ctx := context.Background()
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
	return link.EntryID
}

// 同一条目先 read 再 star：status / star 两条独立保留，push 请求带两个 change；
// 只 Accepted read 时 star 行保留，Accepted 各自按维度删除；Count/Pending 对齐。
func TestSyncSource_Outbox_TwoDimensionsIndependent(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()
	entryID := seedSyncedEntry(t, env)
	now := time.Now().UTC().Format(time.RFC3339)

	// 先 read 再 star：两条独立行，互不覆盖。
	ok, err := env.syncRepo.EnqueueOutbox(ctx, syncTestPluginID, entryID, plugin.SyncActionRead, now)
	require.NoError(t, err)
	require.True(t, ok)
	ok, err = env.syncRepo.EnqueueOutbox(ctx, syncTestPluginID, entryID, plugin.SyncActionStar, now)
	require.NoError(t, err)
	require.True(t, ok)

	items, err := env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Len(t, items, 2)
	byKey := map[syncOutboxKey]repository.PluginSyncOutboxItem{}
	for _, it := range items {
		byKey[syncOutboxKey{key: it.RemoteEntryKey, action: it.Action}] = it
	}
	require.Equal(t, repository.OutboxKindStatus, byKey[syncOutboxKey{"e1", plugin.SyncActionRead}].Kind)
	require.Equal(t, repository.OutboxKindStar, byKey[syncOutboxKey{"e1", plugin.SyncActionStar}].Kind)

	count, err := env.syncRepo.CountOutbox(ctx, syncTestPluginID)
	require.NoError(t, err)
	require.Equal(t, 2, count)
	pending, err := env.syncRepo.PendingOutboxEntryIDs(ctx, syncTestPluginID, []int64{entryID})
	require.NoError(t, err)
	require.True(t, pending[entryID])

	// push：请求必须包含两个不同 action 的 change；只 Accepted read，star 保留。
	var pushedChanges []plugin.SyncChange
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		pushedChanges = append(pushedChanges, req.Changes...)
		return plugin.SyncResponse{Op: plugin.SyncOpPush, Push: &plugin.SyncPushResult{
			Accepted: []plugin.SyncChange{{EntryKey: "e1", Action: plugin.SyncActionRead}},
		}}, nil
	})
	require.NoError(t, env.svc.FlushOutbox(ctx, syncTestPluginID))
	actions := map[string]bool{}
	for _, ch := range pushedChanges {
		actions[ch.Action] = true
	}
	require.True(t, actions[plugin.SyncActionRead])
	require.True(t, actions[plugin.SyncActionStar])

	items, err = env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Len(t, items, 1)
	require.Equal(t, repository.OutboxKindStar, items[0].Kind)
	require.Equal(t, plugin.SyncActionStar, items[0].Action)

	count, err = env.syncRepo.CountOutbox(ctx, syncTestPluginID)
	require.NoError(t, err)
	require.Equal(t, 1, count)

	// 再 Accepted star：清空。
	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return plugin.SyncResponse{Op: plugin.SyncOpPush, Push: &plugin.SyncPushResult{
			Accepted: []plugin.SyncChange{{EntryKey: "e1", Action: plugin.SyncActionStar}},
		}}, nil
	})
	require.NoError(t, env.svc.FlushOutbox(ctx, syncTestPluginID))
	items, err = env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Empty(t, items)
}

// 同维度内 last-wins：read→unread 覆盖 status 行，star→unstar 覆盖 star 行；
// 两维度仍各保留一行。Failed/Accepted 只命中匹配的维度行，不动另一维度。
func TestSyncSource_Outbox_SameDimensionLastWinsAndScopedMatch(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	ctx := context.Background()
	entryID := seedSyncedEntry(t, env)
	now := time.Now().UTC().Format(time.RFC3339)

	// read → unread：status 内 last-wins。
	_, err := env.syncRepo.EnqueueOutbox(ctx, syncTestPluginID, entryID, plugin.SyncActionRead, now)
	require.NoError(t, err)
	_, err = env.syncRepo.EnqueueOutbox(ctx, syncTestPluginID, entryID, plugin.SyncActionUnread, now)
	require.NoError(t, err)
	// star → unstar：star 内 last-wins。
	_, err = env.syncRepo.EnqueueOutbox(ctx, syncTestPluginID, entryID, plugin.SyncActionStar, now)
	require.NoError(t, err)
	_, err = env.syncRepo.EnqueueOutbox(ctx, syncTestPluginID, entryID, plugin.SyncActionUnstar, now)
	require.NoError(t, err)

	items, err := env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Len(t, items, 2)
	byKey := map[syncOutboxKey]repository.PluginSyncOutboxItem{}
	for _, it := range items {
		byKey[syncOutboxKey{key: it.RemoteEntryKey, action: it.Action}] = it
	}
	require.Equal(t, repository.OutboxKindStatus, byKey[syncOutboxKey{"e1", plugin.SyncActionUnread}].Kind)
	require.Equal(t, repository.OutboxKindStar, byKey[syncOutboxKey{"e1", plugin.SyncActionUnstar}].Kind)

	// RecordOutboxFailure 只记匹配维度行：记 star 失败不影响 status 行的 attempts。
	require.NoError(t, env.syncRepo.RecordOutboxFailure(ctx, syncTestPluginID, entryID, plugin.SyncActionUnstar, repository.OutboxKindStar, "boom"))
	items, err = env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	for _, it := range items {
		if it.Action == plugin.SyncActionUnstar {
			require.Equal(t, 1, it.Attempts)
			require.Equal(t, "boom", it.LastError)
		} else {
			require.Zero(t, it.Attempts)
			require.Empty(t, it.LastError)
		}
	}

	// MarkOutboxAccepted 只删匹配维度：只 Accepted unread，unstar 行保留。
	accepted, err := env.syncRepo.MarkOutboxAccepted(ctx, syncTestPluginID, entryID, plugin.SyncActionUnread, repository.OutboxKindStatus)
	require.NoError(t, err)
	require.True(t, accepted)
	items, err = env.syncRepo.ListOutbox(ctx, syncTestPluginID, 10)
	require.NoError(t, err)
	require.Len(t, items, 1)
	require.Equal(t, plugin.SyncActionUnstar, items[0].Action)

	// 未映射条目入队静默不写（返回 false），不产生悬挂行。
	ok, err := env.syncRepo.EnqueueOutbox(ctx, syncTestPluginID, 999999, plugin.SyncActionRead, now)
	require.NoError(t, err)
	require.False(t, ok)
	count, err := env.syncRepo.CountOutbox(ctx, syncTestPluginID)
	require.NoError(t, err)
	require.Equal(t, 1, count)
}
