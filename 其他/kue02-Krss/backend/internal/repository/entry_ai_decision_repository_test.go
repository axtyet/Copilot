package repository_test

import (
	"context"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"

	"github.com/stretchr/testify/require"
)

// TestEntryAIDecisionRepository_SaveAndGet 覆盖 Save 首次写入、冲突覆盖、GetByEntryIDs
// 命中/去重/未落库条目缺省/空入参。
func TestEntryAIDecisionRepository_SaveAndGet(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryAIDecisionRepository(db)
	ctx := context.Background()

	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	entryID := testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("hello"), Content: strPtr("world")})

	require.NoError(t, repo.Save(ctx, model.EntryAIDecision{
		EntryID:     entryID,
		Want:        0.75,
		SkipProb:    0.05,
		Confidence:  0.9,
		Model:       "jev-latest",
		ProfileHash: "hash-a",
	}))

	got, err := repo.GetByEntryIDs(ctx, []int64{entryID})
	require.NoError(t, err)
	require.Len(t, got, 1)
	d := got[entryID]
	require.InDelta(t, 0.75, d.Want, 1e-9)
	require.InDelta(t, 0.05, d.SkipProb, 1e-9)
	require.InDelta(t, 0.9, d.Confidence, 1e-9)
	require.Equal(t, "jev-latest", d.Model)
	require.Equal(t, "hash-a", d.ProfileHash)
	require.False(t, d.DecidedAt.IsZero())

	// 冲突覆盖：同一 entry_id 再写是更新，不是第二条。
	require.NoError(t, repo.Save(ctx, model.EntryAIDecision{
		EntryID:     entryID,
		Want:        0.3,
		SkipProb:    0.8,
		Confidence:  0.7,
		Model:       "gpt-4o-mini",
		ProfileHash: "hash-b",
	}))
	got, err = repo.GetByEntryIDs(ctx, []int64{entryID})
	require.NoError(t, err)
	require.Len(t, got, 1)
	d = got[entryID]
	require.InDelta(t, 0.3, d.Want, 1e-9)
	require.InDelta(t, 0.8, d.SkipProb, 1e-9)
	require.Equal(t, "hash-b", d.ProfileHash)

	// 去重 + 未落库条目：结果里只有已落库的 entryID。
	otherID := testutil.SeedEntry(t, db, model.Entry{FeedID: feedID})
	got, err = repo.GetByEntryIDs(ctx, []int64{entryID, entryID, otherID})
	require.NoError(t, err)
	require.Len(t, got, 1)
	_, ok := got[entryID]
	require.True(t, ok)

	// 空入参直接返回空 map，不报错。
	empty, err := repo.GetByEntryIDs(ctx, nil)
	require.NoError(t, err)
	require.Empty(t, empty)
}

// TestEntryAIDecisionRepository_ListUndecidedOrStale 画像 hash 过期重判：
// 未判定 + hash 不同的条目都返回；hash 相同的跳过；按 published_at DESC, id DESC；limit 生效。
func TestEntryAIDecisionRepository_ListUndecidedOrStale(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryAIDecisionRepository(db)
	ctx := context.Background()

	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	old := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	mid := time.Date(2026, 1, 2, 0, 0, 0, 0, time.UTC)
	newest := time.Date(2026, 1, 3, 0, 0, 0, 0, time.UTC)

	// a：未判定；b：旧画像（hash 不同）；c：当前画像（hash 相同，应跳过）。
	entryA := testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("a"), PublishedAt: &old})
	entryB := testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("b"), PublishedAt: &mid})
	entryC := testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("c"), PublishedAt: &newest})

	require.NoError(t, repo.Save(ctx, model.EntryAIDecision{EntryID: entryB, ProfileHash: "old-hash", Model: "m"}))
	require.NoError(t, repo.Save(ctx, model.EntryAIDecision{EntryID: entryC, ProfileHash: "current-hash", Model: "m"}))

	ids, err := repo.ListUndecidedOrStale(ctx, "current-hash", 10)
	require.NoError(t, err)
	require.Equal(t, []int64{entryB, entryA}, ids, "未判定与 hash 过期的都该返回；当前 hash 的 c 跳过，按 published_at DESC")

	// limit 生效：只取前 2 条。
	ids, err = repo.ListUndecidedOrStale(ctx, "current-hash", 2)
	require.NoError(t, err)
	require.Equal(t, []int64{entryB, entryA}, ids)

	// limit<=0 返回空、不报错。
	empty, err := repo.ListUndecidedOrStale(ctx, "current-hash", 0)
	require.NoError(t, err)
	require.Empty(t, empty)

	// CountByHash 只数当前画像的判定记录。
	count, err := repo.CountByHash(ctx, "current-hash")
	require.NoError(t, err)
	require.Equal(t, 1, count)
	count, err = repo.CountByHash(ctx, "old-hash")
	require.NoError(t, err)
	require.Equal(t, 1, count)
}
