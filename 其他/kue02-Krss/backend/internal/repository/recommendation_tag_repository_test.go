package repository_test

import (
	"context"
	"fmt"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"

	"github.com/stretchr/testify/require"
)

func TestRecommendationRepository_ImpressionsAndDwell(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewRecommendationRepository(db)
	entryRepo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedRepo := repository.NewFeedRepository(db)
	feed, err := feedRepo.Create(ctx, model.Feed{Title: "F", URL: "https://example.com/rss"})
	require.NoError(t, err)
	entry := newFeedbackEntry(t, entryRepo, feed.ID, "A", "https://example.com/a")

	now := time.Now().UTC()
	require.NoError(t, repo.RecordImpressions(ctx, []int64{entry.ID, entry.ID, 999999}, now))
	require.NoError(t, repo.RecordImpressions(ctx, []int64{entry.ID}, now.Add(time.Minute)))

	signals, err := repo.GetEntrySignals(ctx, []int64{entry.ID})
	require.NoError(t, err)
	require.Equal(t, 2, signals[entry.ID].ShownCount)
	require.NotNil(t, signals[entry.ID].LastShownAt)

	// 不存在的条目不记账（INSERT ... SELECT entries）。
	missing, err := repo.GetEntrySignals(ctx, []int64{999999})
	require.NoError(t, err)
	require.Empty(t, missing)

	require.NoError(t, repo.AddDwell(ctx, entry.ID, 4200, now))
	require.NoError(t, repo.AddDwell(ctx, entry.ID, 1800, now))
	signals, err = repo.GetEntrySignals(ctx, []int64{entry.ID})
	require.NoError(t, err)
	require.Equal(t, int64(6000), signals[entry.ID].DwellMs)
}

func TestRecommendationRepository_DwellP75(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewRecommendationRepository(db)
	entryRepo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedRepo := repository.NewFeedRepository(db)
	feed, err := feedRepo.Create(ctx, model.Feed{Title: "F", URL: "https://example.com/rss"})
	require.NoError(t, err)
	target := newFeedbackEntry(t, entryRepo, feed.ID, "target", "https://example.com/t")

	// 直接写 200 条计时样本，验证样本数与最近秩 P75。
	for i := 0; i < 200; i++ {
		var id int64
		if i == 0 {
			id = target.ID
		} else {
			e := newFeedbackEntry(t, entryRepo, feed.ID, fmt.Sprintf("e%d", i), fmt.Sprintf("https://example.com/%d", i))
			id = e.ID
		}
		_, err := db.ExecContext(ctx, `INSERT INTO entry_signals (entry_id, shown_count, dwell_ms) VALUES (?, 0, ?)`, id, int64(3000+i*10))
		require.NoError(t, err)
	}
	// 低于 3s 不算样本。
	short := newFeedbackEntry(t, entryRepo, feed.ID, "short", "https://example.com/short")
	_, err = db.ExecContext(ctx, `INSERT INTO entry_signals (entry_id, shown_count, dwell_ms) VALUES (?, 0, 1000)`, short.ID)
	require.NoError(t, err)

	count, p75, err := repo.DwellSampleStats(ctx)
	require.NoError(t, err)
	require.Equal(t, 200, count)
	// values[i] = 3000 + i*10；idx = int(199*0.75)=149 → 4490。
	require.InDelta(t, 4490, p75, 0.001)
}

func TestRecommendationRepository_AuxSignals(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewRecommendationRepository(db)
	entryRepo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedRepo := repository.NewFeedRepository(db)
	feed, err := feedRepo.Create(ctx, model.Feed{Title: "F", URL: "https://example.com/rss"})
	require.NoError(t, err)
	entry := newFeedbackEntry(t, entryRepo, feed.ID, "A", "https://example.com/aux")

	feedCreated, err := repo.FeedCreatedAts(ctx, []int64{feed.ID})
	require.NoError(t, err)
	require.False(t, feedCreated[feed.ID].IsZero())

	decisionRepo := repository.NewEntryAIDecisionRepository(db)
	require.NoError(t, decisionRepo.Save(ctx, model.EntryAIDecision{
		EntryID: entry.ID, Want: 0.9, SkipProb: 0.1, ProfileHash: "h", Topic: "AI 编程", DecidedAt: time.Now(),
	}))
	require.NoError(t, entryRepo.SetInterested(ctx, entry.ID, true))
	stats, err := repo.TopicActivityStats(ctx)
	require.NoError(t, err)
	require.Len(t, stats, 1)
	require.Equal(t, "AI 编程", stats[0].Topic)
	require.Equal(t, 1, stats[0].HighInteractions)
	require.NotNil(t, stats[0].LastInteractionAt)

	qualityRepo := repository.NewEntryAIQualityRepository(db)
	require.NoError(t, qualityRepo.Save(ctx, model.EntryAIQuality{EntryID: entry.ID, Quality: 80, Category: "评测"}))
	require.NoError(t, entryRepo.SetNotInterested(ctx, entry.ID, true))
	disliked, err := repo.DislikedQualityCategories(ctx)
	require.NoError(t, err)
	require.True(t, disliked["评测"])
}

func TestTagRepository_CandidateActivationMergeAndRecount(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewTagRepository(db)
	entryRepo := repository.NewEntryRepository(db)
	ctx := context.Background()
	feedRepo := repository.NewFeedRepository(db)
	feed, err := feedRepo.Create(ctx, model.Feed{Title: "F", URL: "https://example.com/rss"})
	require.NoError(t, err)

	tag, err := repo.CreateTag(ctx, repository.Tag{Name: "AI 编程", Slug: "ai编程", Type: "topic", Status: "candidate"})
	require.NoError(t, err)
	require.Equal(t, 0, tag.RefCount)

	e1 := newFeedbackEntry(t, entryRepo, feed.ID, "1", "https://example.com/1")
	e2 := newFeedbackEntry(t, entryRepo, feed.ID, "2", "https://example.com/2")
	e3 := newFeedbackEntry(t, entryRepo, feed.ID, "3", "https://example.com/3")

	tag, err = repo.AttachEntryTag(ctx, e1.ID, tag.ID, "jev", 0.9)
	require.NoError(t, err)
	require.Equal(t, 1, tag.RefCount)
	require.Equal(t, "candidate", tag.Status)
	tag, err = repo.AttachEntryTag(ctx, e2.ID, tag.ID, "jev", 0.9)
	require.NoError(t, err)
	require.Equal(t, "candidate", tag.Status)
	tag, err = repo.AttachEntryTag(ctx, e3.ID, tag.ID, "jev", 0.9)
	require.NoError(t, err)
	require.Equal(t, 3, tag.RefCount)
	require.Equal(t, "active", tag.Status)

	// 重复关联幂等，不重复计数。
	tag, err = repo.AttachEntryTag(ctx, e1.ID, tag.ID, "jev", 0.9)
	require.NoError(t, err)
	require.Equal(t, 3, tag.RefCount)

	other, err := repo.CreateTag(ctx, repository.Tag{Name: "大模型", Slug: "大模型", Type: "topic", Status: "active"})
	require.NoError(t, err)
	_, err = repo.AttachEntryTag(ctx, e1.ID, other.ID, "jev", 1)
	require.NoError(t, err)
	require.NoError(t, repo.MergeTag(ctx, tag.ID, other.ID))
	mergedSource, err := repo.GetTag(ctx, tag.ID)
	require.NoError(t, err)
	require.Equal(t, "archived", mergedSource.Status)
	require.NotNil(t, mergedSource.MergedInto)
	require.Equal(t, other.ID, *mergedSource.MergedInto)
	require.Zero(t, mergedSource.RefCount)
	mergedTarget, err := repo.GetTag(ctx, other.ID)
	require.NoError(t, err)
	require.Equal(t, 3, mergedTarget.RefCount)

	ids, total, err := repo.ListEntryIDsByTag(ctx, other.ID, 2, 0)
	require.NoError(t, err)
	require.Equal(t, 3, total)
	require.Len(t, ids, 2)

	// 手动设置标签：清掉旧关联并重算新旧标签 ref_count（已归档标签不允许手动挂回）。
	manualTag, err := repo.CreateTag(ctx, repository.Tag{Name: "工具", Slug: "工具", Type: "topic", Status: "active"})
	require.NoError(t, err)
	require.NoError(t, repo.SetEntryTags(ctx, e1.ID, []int64{manualTag.ID}, "manual"))
	reopened, err := repo.GetTag(ctx, other.ID)
	require.NoError(t, err)
	require.Equal(t, 2, reopened.RefCount)
	manualReloaded, err := repo.GetTag(ctx, manualTag.ID)
	require.NoError(t, err)
	require.Equal(t, 1, manualReloaded.RefCount)
	byEntry, err := repo.ListEntryTags(ctx, []int64{e1.ID})
	require.NoError(t, err)
	require.Len(t, byEntry[e1.ID], 1)
	require.Equal(t, "manual", byEntry[e1.ID][0].Source)
	require.Equal(t, manualTag.ID, byEntry[e1.ID][0].Tag.ID)

	found, err := repo.FindTagBySlugOrAlias(ctx, []string{"大模型"})
	require.NoError(t, err)
	require.NotNil(t, found)
	require.Equal(t, other.ID, found.ID)
}

func TestTagRepository_DeleteRecountAndArchivedSlugRelease(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewTagRepository(db)
	entryRepo := repository.NewEntryRepository(db)
	feedRepo := repository.NewFeedRepository(db)
	ctx := context.Background()
	feed, err := feedRepo.Create(ctx, model.Feed{Title: "F", URL: "https://example.com/delete"})
	require.NoError(t, err)
	tag, err := repo.CreateTag(ctx, repository.Tag{Name: "AI 编程", Slug: "ai编程", Type: "topic", Status: "candidate"})
	require.NoError(t, err)
	for i := 0; i < 3; i++ {
		e := newFeedbackEntry(t, entryRepo, feed.ID, fmt.Sprintf("d%d", i), fmt.Sprintf("https://example.com/d%d", i))
		_, err = repo.AttachEntryTag(ctx, e.ID, tag.ID, "jev", 0.9)
		require.NoError(t, err)
	}
	// 删除订阅级联删除条目与 entry_tags 后，ref_count 必须归零（审查 P1-3）。
	require.NoError(t, feedRepo.Delete(ctx, feed.ID))
	reloaded, err := repo.GetTag(ctx, tag.ID)
	require.NoError(t, err)
	require.Zero(t, reloaded.RefCount)

	// 合并归档后释放 slug，同名重建不再撞 UNIQUE（审查 P1-4）。
	target, err := repo.CreateTag(ctx, repository.Tag{Name: "技术", Slug: "tech", Type: "topic", Status: "active"})
	require.NoError(t, err)
	require.NoError(t, repo.MergeTag(ctx, tag.ID, target.ID))
	archived, err := repo.GetTag(ctx, tag.ID)
	require.NoError(t, err)
	require.Equal(t, "archived", archived.Status)
	require.NotEqual(t, "ai编程", archived.Slug)
	recreated, err := repo.CreateTag(ctx, repository.Tag{Name: "AI 编程", Slug: "ai编程", Type: "topic", Status: "candidate"})
	require.NoError(t, err)
	require.NotEqual(t, tag.ID, recreated.ID)
}

func TestTagRepository_DeleteTargetClearsMergedIntoAndClampsConfidence(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewTagRepository(db)
	entryRepo := repository.NewEntryRepository(db)
	feedRepo := repository.NewFeedRepository(db)
	ctx := context.Background()
	feed, err := feedRepo.Create(ctx, model.Feed{Title: "F", URL: "https://example.com/merge-del"})
	require.NoError(t, err)
	entry := newFeedbackEntry(t, entryRepo, feed.ID, "x", "https://example.com/merge-del-x")
	source, err := repo.CreateTag(ctx, repository.Tag{Name: "源", Slug: "源", Type: "topic", Status: "active"})
	require.NoError(t, err)
	target, err := repo.CreateTag(ctx, repository.Tag{Name: "目标", Slug: "目标", Type: "topic", Status: "active"})
	require.NoError(t, err)
	require.NoError(t, repo.MergeTag(ctx, source.ID, target.ID))
	require.NoError(t, repo.DeleteTag(ctx, target.ID))
	archived, err := repo.GetTag(ctx, source.ID)
	require.NoError(t, err)
	require.Nil(t, archived.MergedInto, "删合并目标后不应留悬空 merged_into")

	tag, err := repo.CreateTag(ctx, repository.Tag{Name: "置信度", Slug: "置信度", Type: "topic", Status: "active"})
	require.NoError(t, err)
	_, err = repo.AttachEntryTag(ctx, entry.ID, tag.ID, "jev", 3.7)
	require.NoError(t, err)
	tags, err := repo.ListEntryTags(ctx, []int64{entry.ID})
	require.NoError(t, err)
	require.Len(t, tags[entry.ID], 1)
	require.LessOrEqual(t, tags[entry.ID][0].Confidence, 1.0)
	require.GreaterOrEqual(t, tags[entry.ID][0].Confidence, 0.0)
}

func TestTagRepository_ManualArchiveClearsEntryTagsAndRefCount(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewTagRepository(db)
	entryRepo := repository.NewEntryRepository(db)
	feedRepo := repository.NewFeedRepository(db)
	ctx := context.Background()
	feed, err := feedRepo.Create(ctx, model.Feed{Title: "F", URL: "https://example.com/archive-patch"})
	require.NoError(t, err)
	entry := newFeedbackEntry(t, entryRepo, feed.ID, "archive", "https://example.com/archive-patch-entry")
	tag, err := repo.CreateTag(ctx, repository.Tag{Name: "手动归档", Slug: "手动归档", Type: "topic", Status: "active"})
	require.NoError(t, err)
	tagged, err := repo.AttachEntryTag(ctx, entry.ID, tag.ID, "jev", 1)
	require.NoError(t, err)
	require.Equal(t, 1, tagged.RefCount)
	tagged.Status = "archived"
	require.NoError(t, repo.UpdateTag(ctx, tagged))
	archived, err := repo.GetTag(ctx, tag.ID)
	require.NoError(t, err)
	require.Equal(t, "archived", archived.Status)
	require.Zero(t, archived.RefCount)
	tags, err := repo.ListEntryTags(ctx, []int64{entry.ID})
	require.NoError(t, err)
	require.Empty(t, tags[entry.ID])
}
