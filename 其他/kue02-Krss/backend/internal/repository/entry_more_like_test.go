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

// 「多看这类」置真：more_like=1、read=1，清 interested/not_interested；置假只撤销 more_like。
func TestEntryRepository_SetMoreLike(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	entry := newFeedbackEntry(t, repo, feedID, "多看", "https://example.com/more-like")

	require.NoError(t, repo.SetMoreLike(ctx, entry.ID, true))
	fetched, err := repo.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	require.True(t, fetched.MoreLike)
	require.True(t, fetched.Read)
	require.False(t, fetched.Interested)
	require.False(t, fetched.NotInterested)

	require.NoError(t, repo.SetMoreLike(ctx, entry.ID, false))
	fetched, err = repo.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	require.False(t, fetched.MoreLike)
}

// 同一篇只认最后一次显式选择：三种正/负标记互清 more_like。
func TestEntryRepository_ExplicitFlagsMutualClear(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})

	// more_like → 置感兴趣：清 more_like。
	e1 := newFeedbackEntry(t, repo, feedID, "a", "https://example.com/a")
	require.NoError(t, repo.SetMoreLike(ctx, e1.ID, true))
	require.NoError(t, repo.SetInterested(ctx, e1.ID, true))
	fetched, err := repo.GetByID(ctx, e1.ID)
	require.NoError(t, err)
	require.True(t, fetched.Interested)
	require.False(t, fetched.MoreLike)

	// more_like → 置不感兴趣：清 more_like。
	e2 := newFeedbackEntry(t, repo, feedID, "b", "https://example.com/b")
	require.NoError(t, repo.SetMoreLike(ctx, e2.ID, true))
	require.NoError(t, repo.SetNotInterested(ctx, e2.ID, true))
	fetched, err = repo.GetByID(ctx, e2.ID)
	require.NoError(t, err)
	require.True(t, fetched.NotInterested)
	require.False(t, fetched.MoreLike)

	// 感兴趣 → 置 more_like：清 interested。
	e3 := newFeedbackEntry(t, repo, feedID, "c", "https://example.com/c")
	require.NoError(t, repo.SetInterested(ctx, e3.ID, true))
	require.NoError(t, repo.SetMoreLike(ctx, e3.ID, true))
	fetched, err = repo.GetByID(ctx, e3.ID)
	require.NoError(t, err)
	require.True(t, fetched.MoreLike)
	require.False(t, fetched.Interested)

	// 不感兴趣 → 置 more_like：清 not_interested。
	e4 := newFeedbackEntry(t, repo, feedID, "d", "https://example.com/d")
	require.NoError(t, repo.SetNotInterested(ctx, e4.ID, true))
	require.NoError(t, repo.SetMoreLike(ctx, e4.ID, true))
	fetched, err = repo.GetByID(ctx, e4.ID)
	require.NoError(t, err)
	require.True(t, fetched.MoreLike)
	require.False(t, fetched.NotInterested)
}

// 批量标已读不计正向：UpdateManyReadStatus 不写 read_completed。
func TestEntryRepository_BatchReadDoesNotWriteReadCompleted(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	e1 := newFeedbackEntry(t, repo, feedID, "x", "https://example.com/x")
	e2 := newFeedbackEntry(t, repo, feedID, "y", "https://example.com/y")

	// 先置一段 read_completed 基线：批量已读不得新增、也不得抹掉既有读完记录。
	require.NoError(t, repo.MarkReadComplete(ctx, e1.ID))

	require.NoError(t, repo.UpdateManyReadStatus(ctx, []int64{e1.ID, e2.ID}, true))

	f1, err := repo.GetByID(ctx, e1.ID)
	require.NoError(t, err)
	require.True(t, f1.ReadCompleted, "既有读完记录保留")
	f2, err := repo.GetByID(ctx, e2.ID)
	require.NoError(t, err)
	require.False(t, f2.ReadCompleted, "批量标已读不产生正样本 read_completed")

	// MarkAllAsRead 同样只标已读，不写 read_completed。
	e3 := newFeedbackEntry(t, repo, feedID, "z", "https://example.com/z")
	require.NoError(t, repo.MarkAllAsRead(ctx, nil, nil, nil))
	f3, err := repo.GetByID(ctx, e3.ID)
	require.NoError(t, err)
	require.True(t, f3.Read)
	require.False(t, f3.ReadCompleted, "全部标已读不产生 read_completed 正样本")

	// 批量标已读的条目不进画像正例样本。
	samples, err := repo.ListRecentFeedbackSamples(ctx, 20, 20)
	require.NoError(t, err)
	for _, s := range samples {
		require.NotEqual(t, e2.ID, s.EntryID, "批量标已读的条目不进画像正例")
		require.NotEqual(t, e3.ID, s.EntryID, "全部标已读的条目不进画像正例")
	}
}

// more_like 进入画像正例样本（OR 口径，kind=more_like）；只打开不进正例。
func TestEntryRepository_MoreLikeIsPositiveSample(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	ml := newFeedbackEntry(t, repo, feedID, "多看样本", "https://example.com/ml")
	require.NoError(t, repo.SetMoreLike(ctx, ml.ID, true))

	// 仅打开、无显式反馈的条目不进正例。
	opened := newFeedbackEntry(t, repo, feedID, "只打开", "https://example.com/opened")
	_, _, err := repo.MarkOpened(ctx, opened.ID)
	require.NoError(t, err)

	samples, err := repo.ListRecentFeedbackSamples(ctx, 20, 20)
	require.NoError(t, err)

	var moreLikeSample *repository.FeedbackSample
	for i := range samples {
		if samples[i].EntryID == ml.ID {
			s := samples[i]
			moreLikeSample = &s
		}
	}
	require.NotNil(t, moreLikeSample, "more_like 条目应进入样本")
	require.True(t, moreLikeSample.Positive)
	require.Equal(t, "more_like", moreLikeSample.Kind)

	for _, s := range samples {
		require.NotEqual(t, opened.ID, s.EntryID, "只打开不进正例")
	}
}

// more_like 条目即使有长停留，也只作为显式正例出现一次，不会被隐式正例重复计入。
func TestEntryRepository_MoreLikeLongDwellSinglePositiveSample(t *testing.T) {
	db := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(db)
	recRepo := repository.NewRecommendationRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	e := newFeedbackEntry(t, entryRepo, feedID, "多看+长停留", "https://example.com/more-like-dwell")
	require.NoError(t, entryRepo.SetMoreLike(ctx, e.ID, true))
	require.NoError(t, recRepo.AddDwell(ctx, e.ID, 60000, time.Now()))

	samples, err := entryRepo.ListRecentFeedbackSamples(ctx, 20, 20)
	require.NoError(t, err)
	count := 0
	for _, s := range samples {
		if s.EntryID == e.ID {
			count++
			require.True(t, s.Positive)
		}
	}
	require.Equal(t, 1, count, "同一篇 more_like + 长停留只出现一次正例样本")
}

// 切走/快速划过（低停留、未已读、无显式反馈）不进负例样本；只有多次曝光未打开才是隐式负例。
func TestEntryRepository_QuickSwipeNoNegativeSample(t *testing.T) {
	db := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(db)
	recRepo := repository.NewRecommendationRepository(db)
	ctx := context.Background()
	now := time.Now()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})

	// 低停留（低于长停留阈值）、未打开、未已读、无显式反馈：切走/快速划过，不产生负例。
	swiped := newFeedbackEntry(t, entryRepo, feedID, "快速划过", "https://example.com/swipe")
	require.NoError(t, recRepo.AddDwell(ctx, swiped.ID, 1000, now))

	// 多次曝光但始终未打开/未阅读：隐式负例。
	unopened := newFeedbackEntry(t, entryRepo, feedID, "曝光未点开", "https://example.com/unopened")
	require.NoError(t, recRepo.RecordImpressions(ctx, []int64{unopened.ID}, now))
	require.NoError(t, recRepo.RecordImpressions(ctx, []int64{unopened.ID}, now))

	samples, err := entryRepo.ListRecentFeedbackSamples(ctx, 20, 20)
	require.NoError(t, err)

	var swipedSample, unopenedSample *repository.FeedbackSample
	for i := range samples {
		switch samples[i].EntryID {
		case swiped.ID:
			s := samples[i]
			swipedSample = &s
		case unopened.ID:
			s := samples[i]
			unopenedSample = &s
		}
	}
	require.Nil(t, swipedSample, "低停留切走不进任何样本，更不进负例")
	require.NotNil(t, unopenedSample, "多次曝光未打开应进入隐式负例")
	require.False(t, unopenedSample.Positive)
}

// 取消星标：FeedFeedbackStats 的 starred 计数立即回落到 0，无历史残留加分。
func TestEntryRepository_UnstarNoResidualPositive(t *testing.T) {
	db := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	e := newFeedbackEntry(t, entryRepo, feedID, "星标后取消", "https://example.com/unstar")

	require.NoError(t, entryRepo.UpdateStarredStatus(ctx, e.ID, true))
	since := time.Now().Add(-time.Hour)
	stats, err := entryRepo.FeedFeedbackStats(ctx, since)
	require.NoError(t, err)
	require.Equal(t, 1, stats[feedID].Starred)

	require.NoError(t, entryRepo.UpdateStarredStatus(ctx, e.ID, false))
	stats, err = entryRepo.FeedFeedbackStats(ctx, since)
	require.NoError(t, err)
	s := stats[feedID]
	require.Equal(t, 0, s.Starred, "取消星标后 starred 计数回落，无残留")
	require.Equal(t, 0, s.Interested)
	require.Equal(t, 0, s.ReadCompleted)
	require.Equal(t, 0, s.NotInterested)
}

// 来源分统计：more_like 计一次正反馈；同一篇已星标/读完/感兴趣时不再重复计入 MoreLike。
func TestEntryRepository_FeedFeedbackStatsMoreLikeDedup(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	onlyMoreLike := newFeedbackEntry(t, repo, feedID, "仅多看", "https://example.com/only-more")
	require.NoError(t, repo.SetMoreLike(ctx, onlyMoreLike.ID, true))

	starredAndMoreLike := newFeedbackEntry(t, repo, feedID, "星标+多看", "https://example.com/star-more")
	require.NoError(t, repo.UpdateStarredStatus(ctx, starredAndMoreLike.ID, true))
	require.NoError(t, repo.SetMoreLike(ctx, starredAndMoreLike.ID, true))

	stats, err := repo.FeedFeedbackStats(ctx, time.Now().Add(-time.Hour))
	require.NoError(t, err)
	require.Equal(t, 1, stats[feedID].Starred)
	require.Equal(t, 1, stats[feedID].MoreLike, "仅「多看这类」的条目计入来源正反馈，星标同篇已计不重复")
}
