package repository_test

import (
	"context"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

func ptrTime(t time.Time) *time.Time {
	return &t
}

func TestFeedRepository_GetStats_EmptyFeed(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewFeedRepository(db)
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "Empty", URL: "https://example.com/empty"})

	now := time.Date(2026, 12, 28, 12, 0, 0, 0, time.UTC)
	stats, err := repo.GetStats(context.Background(), feedID, now)
	require.NoError(t, err)
	require.Nil(t, stats.LatestEntryAt)
	require.Equal(t, 0, stats.RecentCount)
	require.Equal(t, [4]int{}, stats.WeeklyCounts)
}

func TestFeedRepository_GetStats_WindowsAndBoundaries(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewFeedRepository(db)
	ctx := context.Background()
	now := time.Date(2026, 12, 28, 12, 0, 0, 0, time.UTC)

	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "Stats", URL: "https://example.com/stats"})
	otherFeedID := testutil.SeedFeed(t, db, model.Feed{Title: "Other", URL: "https://example.com/other"})

	day := 24 * time.Hour
	// 本周（bucket 3）：now 本身与整 7 天前边界（左闭归本周）
	testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("now"), PublishedAt: ptrTime(now)})
	testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("1h ago"), PublishedAt: ptrTime(now.Add(-time.Hour))})
	testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("7d ago boundary"), PublishedAt: ptrTime(now.Add(-7 * day))})
	// 第 3 周（bucket 2，[now-14d, now-7d)）：恰好 7 天前再早 1ns 归上一桶
	testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("7d ago -1ns"), PublishedAt: ptrTime(now.Add(-7*day - time.Nanosecond))})
	testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("10d ago"), PublishedAt: ptrTime(now.Add(-10 * day))})
	testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("14d ago boundary"), PublishedAt: ptrTime(now.Add(-14 * day))})
	// 第 2 周（bucket 1，[now-21d, now-14d)）
	testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("15d ago"), PublishedAt: ptrTime(now.Add(-15 * day))})
	testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("21d ago boundary"), PublishedAt: ptrTime(now.Add(-21 * day))})
	// 第 1 周（bucket 0，[now-28d, now-21d)）
	testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("25d ago"), PublishedAt: ptrTime(now.Add(-25 * day))})
	testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("28d ago boundary"), PublishedAt: ptrTime(now.Add(-28 * day))})

	// 窗外：早 1ns、未来、无发布时间、非法时间，都不计入统计
	testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("28d ago -1ns"), PublishedAt: ptrTime(now.Add(-28*day - time.Nanosecond))})
	testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("future"), PublishedAt: ptrTime(now.Add(time.Hour))})
	testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("no published at")})
	badEntryID := testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("bad time"), PublishedAt: ptrTime(now.Add(-2 * day))})
	_, err := db.ExecContext(ctx, `UPDATE entries SET published_at = 'not-a-time' WHERE id = ?`, badEntryID)
	require.NoError(t, err)

	// 别的订阅的条目不计入
	testutil.SeedEntry(t, db, model.Entry{FeedID: otherFeedID, Title: strPtr("other feed"), PublishedAt: ptrTime(now.Add(-time.Minute))})

	stats, err := repo.GetStats(ctx, feedID, now)
	require.NoError(t, err)
	require.NotNil(t, stats.LatestEntryAt)
	// 最新条目按发布时间取最大值（即使晚于 now 的未来条目也参与 latest 的排序）
	require.True(t, stats.LatestEntryAt.Equal(now.Add(time.Hour)))
	require.Equal(t, 10, stats.RecentCount)
	require.Equal(t, [4]int{2, 2, 3, 3}, stats.WeeklyCounts)

	// 去掉未来条目后，latest 回到 now，计数口径不变
	_, err = db.ExecContext(ctx, `DELETE FROM entries WHERE feed_id = ? AND published_at = ?`, feedID, now.Add(time.Hour).UTC().Format(time.RFC3339Nano))
	require.NoError(t, err)
	stats, err = repo.GetStats(ctx, feedID, now)
	require.NoError(t, err)
	require.NotNil(t, stats.LatestEntryAt)
	require.True(t, stats.LatestEntryAt.Equal(now))
	require.Equal(t, 10, stats.RecentCount)
	require.Equal(t, [4]int{2, 2, 3, 3}, stats.WeeklyCounts)
}

func TestFeedRepository_GetStats_OnlyInvalidTimes(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewFeedRepository(db)
	ctx := context.Background()
	now := time.Date(2026, 12, 28, 12, 0, 0, 0, time.UTC)

	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "Bad", URL: "https://example.com/bad"})
	_, err := db.ExecContext(
		ctx,
		`INSERT INTO entries (id, feed_id, hash, title, published_at, read, starred, created_at, updated_at) VALUES (?, ?, 'hash-bad-1', 'bad', 'garbage', 0, 0, ?, ?)`,
		int64(900001), feedID, now.Format(time.RFC3339), now.Format(time.RFC3339),
	)
	require.NoError(t, err)

	stats, err := repo.GetStats(ctx, feedID, now)
	require.NoError(t, err)
	require.Nil(t, stats.LatestEntryAt)
	require.Equal(t, 0, stats.RecentCount)
	require.Equal(t, [4]int{}, stats.WeeklyCounts)
}

func TestFeedRepository_GetStats_NullPublishedAt(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewFeedRepository(db)
	ctx := context.Background()
	now := time.Date(2026, 12, 28, 12, 0, 0, 0, time.UTC)

	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "Null", URL: "https://example.com/null"})
	_, err := db.ExecContext(
		ctx,
		`INSERT INTO entries (id, feed_id, hash, title, published_at, read, starred, created_at, updated_at) VALUES (?, ?, 'hash-null-1', 'null', NULL, 0, 0, ?, ?)`,
		int64(900002), feedID, now.Format(time.RFC3339), now.Format(time.RFC3339),
	)
	require.NoError(t, err)

	stats, err := repo.GetStats(ctx, feedID, now)
	require.NoError(t, err)
	require.Nil(t, stats.LatestEntryAt)
	require.Equal(t, 0, stats.RecentCount)
}

// 边界：published_at 带纳秒/时区偏移的 RFC3339 文本都必须与 Go 时间解析同口径。
func TestFeedRepository_GetStats_RFC3339Variants(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewFeedRepository(db)
	ctx := context.Background()
	now := time.Date(2026, 12, 28, 12, 0, 0, 0, time.UTC)

	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "Variants", URL: "https://example.com/variants"})
	insert := func(id int64, raw string) {
		t.Helper()
		_, err := db.ExecContext(
			ctx,
			`INSERT INTO entries (id, feed_id, hash, title, published_at, read, starred, created_at, updated_at) VALUES (?, ?, ?, 't', ?, 0, 0, ?, ?)`,
			id, feedID, raw, raw, now.Format(time.RFC3339), now.Format(time.RFC3339),
		)
		require.NoError(t, err)
	}
	// 带偏移但等价的 UTC 时间（北京时间 20 点 = UTC 12 点）：28 天前边界计入
	insert(900101, "2026-11-30T20:00:00+08:00")
	// 带毫秒的最近条目：最新时间应取它
	insert(900102, "2026-12-28T11:59:59.123Z")
	// 纳秒级早于 28 天边界 1 纳秒：不计入（SQLite 截到毫秒也不能误收）
	insert(900103, "2026-11-30T11:59:59.999999999Z")

	stats, err := repo.GetStats(ctx, feedID, now)
	require.NoError(t, err)
	require.NotNil(t, stats.LatestEntryAt)
	require.True(t, stats.LatestEntryAt.Equal(time.Date(2026, 12, 28, 11, 59, 59, 123000000, time.UTC)))
	require.Equal(t, 2, stats.RecentCount)
	require.Equal(t, [4]int{1, 0, 0, 1}, stats.WeeklyCounts)
}
