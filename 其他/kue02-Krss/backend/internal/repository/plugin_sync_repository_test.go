package repository_test

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

func newSyncRepo(t *testing.T) (context.Context, repository.PluginSyncRepository, int64, int64) {
	t.Helper()
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "https://example.com/feed.xml", Type: "article"})
	url := "https://example.com/1"
	entryID := testutil.SeedEntry(t, db, model.Entry{
		FeedID: feedID,
		Hash:   "h1",
		URL:    &url,
	})
	return ctx, repository.NewPluginSyncRepository(db), feedID, entryID
}

func TestPluginSyncRepository_MultiAliasLinks(t *testing.T) {
	ctx, repo, feedID, entryID := newSyncRepo(t)
	now := time.Now().UTC().Format(time.RFC3339)

	// 同一本地 entry 挂两个远端别名：均可落库，远端状态持久化。
	require.NoError(t, repo.UpsertEntryLink(ctx, "mf", "a1", entryID, feedID, true, false, now))
	require.NoError(t, repo.UpsertEntryLink(ctx, "mf", "a2", entryID, feedID, false, true, now))

	links, err := repo.ListEntryLinksByEntryID(ctx, "mf", entryID)
	require.NoError(t, err)
	require.Len(t, links, 2)
	require.Equal(t, "a1", links[0].RemoteEntryKey)
	require.Equal(t, "a2", links[1].RemoteEntryKey)
	require.True(t, links[0].RemoteRead)
	require.False(t, links[0].RemoteStarred)
	require.False(t, links[1].RemoteRead)
	require.True(t, links[1].RemoteStarred)
	require.Equal(t, entryID, links[0].EntryID)

	// 按远端 key 反查仍然成立。
	link, err := repo.GetEntryLink(ctx, "mf", "a2")
	require.NoError(t, err)
	require.NotNil(t, link)
	require.Equal(t, entryID, link.EntryID)

	all, err := repo.ListEntryLinks(ctx, "mf")
	require.NoError(t, err)
	require.Len(t, all, 2)

	// 更新既有别名：entry/feed 与远端状态一起覆盖。
	require.NoError(t, repo.UpsertEntryLink(ctx, "mf", "a1", entryID, feedID, false, false, now))
	link, err = repo.GetEntryLink(ctx, "mf", "a1")
	require.NoError(t, err)
	require.False(t, link.RemoteRead)
	require.False(t, link.RemoteStarred)
}

func TestPluginSyncRepository_MarkEntryLinkRemoteState(t *testing.T) {
	ctx, repo, feedID, entryID := newSyncRepo(t)
	now := time.Now().UTC().Format(time.RFC3339)
	require.NoError(t, repo.UpsertEntryLink(ctx, "mf", "a1", entryID, feedID, false, false, now))

	require.NoError(t, repo.MarkEntryLinkRemoteState(ctx, "mf", "a1", plugin.SyncActionRead))
	link, err := repo.GetEntryLink(ctx, "mf", "a1")
	require.NoError(t, err)
	require.True(t, link.RemoteRead)
	require.False(t, link.RemoteStarred)

	require.NoError(t, repo.MarkEntryLinkRemoteState(ctx, "mf", "a1", plugin.SyncActionStar))
	link, _ = repo.GetEntryLink(ctx, "mf", "a1")
	require.True(t, link.RemoteRead)
	require.True(t, link.RemoteStarred)

	require.NoError(t, repo.MarkEntryLinkRemoteState(ctx, "mf", "a1", plugin.SyncActionUnread))
	require.NoError(t, repo.MarkEntryLinkRemoteState(ctx, "mf", "a1", plugin.SyncActionUnstar))
	link, _ = repo.GetEntryLink(ctx, "mf", "a1")
	require.False(t, link.RemoteRead)
	require.False(t, link.RemoteStarred)
}

func TestPluginSyncRepository_ListOutboxSingleRowPerParent(t *testing.T) {
	ctx, repo, feedID, entryID := newSyncRepo(t)
	now := time.Now().UTC().Format(time.RFC3339)

	// 两个别名映射到同一本地 entry。
	require.NoError(t, repo.UpsertEntryLink(ctx, "mf", "a1", entryID, feedID, false, false, now))
	require.NoError(t, repo.UpsertEntryLink(ctx, "mf", "a2", entryID, feedID, false, false, now))

	// 入队两次：多映射不得把一行扇成多行。
	ok, err := repo.EnqueueOutbox(ctx, "mf", entryID, plugin.SyncActionRead, now)
	require.NoError(t, err)
	require.True(t, ok)
	ok, err = repo.EnqueueOutbox(ctx, "mf", entryID, plugin.SyncActionRead, now)
	require.NoError(t, err)
	require.True(t, ok)

	items, err := repo.ListOutbox(ctx, "mf", 20)
	require.NoError(t, err)
	require.Len(t, items, 1)
	require.Equal(t, entryID, items[0].EntryID)
	// RemoteEntryKey 取确定性首个别名（最小 remote_entry_key）。
	require.Equal(t, "a1", items[0].RemoteEntryKey)
	require.Equal(t, plugin.SyncActionRead, items[0].Action)

	// 未映射条目入队静默不写。
	ok, err = repo.EnqueueOutbox(ctx, "mf", 999999, plugin.SyncActionRead, now)
	require.NoError(t, err)
	require.False(t, ok)
	items, err = repo.ListOutbox(ctx, "mf", 20)
	require.NoError(t, err)
	require.Len(t, items, 1)
}
