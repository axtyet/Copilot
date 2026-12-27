package repository_test

import (
	"context"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"

	"github.com/stretchr/testify/require"
)

// TestEntryAIQualityRepository 黑盒覆盖 issue #12 质量打分仓储：
// Save 首次写入、Save 冲突覆盖、GetBatch 命中/去重/未落库条目缺省。
func TestEntryAIQualityRepository(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryAIQualityRepository(db)
	ctx := context.Background()

	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	entryID := testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("hello"), Content: strPtr("world")})

	// 首次 Save
	err := repo.Save(ctx, model.EntryAIQuality{
		EntryID:       entryID,
		Quality:       75,
		Category:      "评测",
		IsAd:          false,
		AdProb:        0.12,
		IsClickbait:   true,
		ClickbaitProb: 0.83,
		Confidence:    0.9,
		Model:         "jev-latest",
		ProviderName:  "typesafe",
		Details:       `{"reason":"ok"}`,
	})
	require.NoError(t, err)

	got, err := repo.GetBatch(ctx, []int64{entryID})
	require.NoError(t, err)
	require.Len(t, got, 1)
	q := got[entryID]
	require.Equal(t, 75, q.Quality)
	require.Equal(t, "评测", q.Category)
	require.False(t, q.IsAd)
	require.InDelta(t, 0.12, q.AdProb, 1e-9)
	require.True(t, q.IsClickbait)
	require.InDelta(t, 0.83, q.ClickbaitProb, 1e-9)
	require.InDelta(t, 0.9, q.Confidence, 1e-9)
	require.Equal(t, "jev-latest", q.Model)
	require.Equal(t, "typesafe", q.ProviderName)
	require.Equal(t, `{"reason":"ok"}`, q.Details)
	require.False(t, q.UpdatedAt.IsZero())

	// 冲突覆盖：同一 entry_id 再写，应该是更新而不是第二条
	err = repo.Save(ctx, model.EntryAIQuality{
		EntryID:      entryID,
		Quality:      40,
		Category:     "推广软文",
		IsAd:         true,
		AdProb:       0.97,
		Model:        "gpt-4o-mini",
		ProviderName: "openai",
	})
	require.NoError(t, err)
	got, err = repo.GetBatch(ctx, []int64{entryID})
	require.NoError(t, err)
	require.Len(t, got, 1)
	q = got[entryID]
	require.Equal(t, 40, q.Quality)
	require.Equal(t, "推广软文", q.Category)
	require.True(t, q.IsAd)
	require.InDelta(t, 0.97, q.AdProb, 1e-9)

	// 去重 + 未落库条目：结果里只有已落库的 entryID
	otherID := testutil.SeedEntry(t, db, model.Entry{FeedID: feedID})
	got, err = repo.GetBatch(ctx, []int64{entryID, entryID, otherID})
	require.NoError(t, err)
	require.Len(t, got, 1)
	_, ok := got[entryID]
	require.True(t, ok)

	// 空入参直接返回空 map，不报错
	empty, err := repo.GetBatch(ctx, nil)
	require.NoError(t, err)
	require.Empty(t, empty)
}

func strPtr(s string) *string { return &s }

// TestEntryAIQualityRepository_ListRecent 设置页「质量打分预览」历史：
// 按最近一次打分时间倒序（重打会把该条顶到最前）、limit 生效、带出标题与订阅名、已删条目跳过。
func TestEntryAIQualityRepository_ListRecent(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryAIQualityRepository(db)
	ctx := context.Background()

	feedA := testutil.SeedFeed(t, db, model.Feed{Title: "小众软件", URL: "feed-a"})
	feedB := testutil.SeedFeed(t, db, model.Feed{Title: "少数派", URL: "feed-b"})
	entryA := testutil.SeedEntry(t, db, model.Entry{FeedID: feedA, Title: strPtr("A 文章")})
	entryB := testutil.SeedEntry(t, db, model.Entry{FeedID: feedB, Title: strPtr("B 文章")})

	// 两条都是早先打过分的（时间用 SQL 固定成 2026-01-01），随后把 A 重打一次：
	// 重打只覆盖分数、保留首次 created_at，但 updated_at 刷新成现在 → A 应该排到最前。
	require.NoError(t, repo.Save(ctx, model.EntryAIQuality{EntryID: entryA, Quality: 60, Model: "jev-latest"}))
	require.NoError(t, repo.Save(ctx, model.EntryAIQuality{EntryID: entryB, Quality: 80, Model: "jev-latest"}))
	_, err := db.ExecContext(ctx,
		`UPDATE entry_ai_quality SET created_at = '2026-01-01T00:00:00Z', updated_at = '2026-01-01T00:00:00Z'`)
	require.NoError(t, err)
	require.NoError(t, repo.Save(ctx, model.EntryAIQuality{EntryID: entryA, Quality: 70, Model: "jev-latest"}))

	records, err := repo.ListRecent(ctx, 10)
	require.NoError(t, err)
	require.Len(t, records, 2)
	require.Equal(t, entryA, records[0].Quality.EntryID, "最近重打过的条目应排第一")
	require.Equal(t, 70, records[0].Quality.Quality)
	require.Equal(t, "A 文章", records[0].Title)
	require.Equal(t, feedA, records[0].FeedID)
	require.Equal(t, "小众软件", records[0].Feed)
	require.False(t, records[0].Quality.UpdatedAt.IsZero())
	require.Equal(t, "少数派", records[1].Feed)

	// limit 生效
	limited, err := repo.ListRecent(ctx, 1)
	require.NoError(t, err)
	require.Len(t, limited, 1)
	require.Equal(t, entryA, limited[0].Quality.EntryID)

	// 条目被删掉后，它的打分记录不再出现（INNER JOIN entries）
	_, err = db.ExecContext(ctx, `DELETE FROM entries WHERE id = ?`, entryB)
	require.NoError(t, err)
	records, err = repo.ListRecent(ctx, 10)
	require.NoError(t, err)
	require.Len(t, records, 1)
	require.Equal(t, entryA, records[0].Quality.EntryID)

	// limit <= 0 返回空、不报错
	empty, err := repo.ListRecent(ctx, 0)
	require.NoError(t, err)
	require.Empty(t, empty)
}
