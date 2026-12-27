package repository_test

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

func TestPodcastTranscriptRepository_EntryUpsertSyncsSources(t *testing.T) {
	db := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(db)
	transcriptRepo := repository.NewPodcastTranscriptRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "字幕播客", URL: "https://example.com/feed", Type: "podcast"})
	entry := model.Entry{
		FeedID:       feedID,
		Hash:         "transcript-sources-1",
		Title:        ptr("第 1 期"),
		URL:          ptr("https://example.com/ep1"),
		EnclosureURL: ptr("https://example.com/ep1.mp3"),
		TranscriptSources: []model.PodcastTranscriptSource{
			{URL: "https://example.com/ep1.srt", Type: "application/x-subrip", Language: "zh"},
			{URL: "https://example.com/ep1.vtt", Type: "text/vtt", Language: "zh", Rel: "captions"},
		},
	}
	require.NoError(t, entryRepo.CreateOrUpdate(ctx, entry))
	stored, err := entryRepo.GetExistingEntry(ctx, feedID, "transcript-sources-1", "")
	require.NoError(t, err)
	require.NotNil(t, stored)
	// 刷新比较前读旧条目时必须带回字幕来源，否则 entryContentEqual 每次都判不等。
	require.Equal(t, entry.TranscriptSources, stored.TranscriptSources)

	sources, err := transcriptRepo.GetTranscriptSources(ctx, stored.ID)
	require.NoError(t, err)
	require.Equal(t, []model.PodcastTranscriptSource{
		{URL: "https://example.com/ep1.srt", Type: "application/x-subrip", Language: "zh"},
		{URL: "https://example.com/ep1.vtt", Type: "text/vtt", Language: "zh", Rel: "captions"},
	}, sources)

	// 刷新后用新来源整体替换旧来源（包含走 SkippingTombstones 的入库路径）。
	entry.TranscriptSources = []model.PodcastTranscriptSource{
		{URL: "https://example.com/ep1.json", Type: "application/json", Language: "en"},
	}
	written, err := entryRepo.CreateOrUpdateSkippingTombstones(ctx, entry)
	require.NoError(t, err)
	require.True(t, written)

	sources, err = transcriptRepo.GetTranscriptSources(ctx, stored.ID)
	require.NoError(t, err)
	require.Equal(t, []model.PodcastTranscriptSource{
		{URL: "https://example.com/ep1.json", Type: "application/json", Language: "en"},
	}, sources)
	// 列表查询带出字幕角标标记。
	listed, err := entryRepo.List(ctx, repository.EntryListFilter{FeedID: &feedID, Limit: 10})
	require.NoError(t, err)
	require.Len(t, listed, 1)
	require.True(t, listed[0].HasTranscript)

	// 来源为空时清空旧行。
	entry.TranscriptSources = nil
	require.NoError(t, entryRepo.CreateOrUpdate(ctx, entry))
	sources, err = transcriptRepo.GetTranscriptSources(ctx, stored.ID)
	require.NoError(t, err)
	require.Empty(t, sources)
	listed, err = entryRepo.List(ctx, repository.EntryListFilter{FeedID: &feedID, Limit: 10})
	require.NoError(t, err)
	require.Len(t, listed, 1)
	require.False(t, listed[0].HasTranscript)
}

func TestPodcastTranscriptRepository_JobLifecycle(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPodcastTranscriptRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "播客", URL: "https://example.com/job-feed", Type: "podcast"})
	entryID := testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: ptr("ep1"), URL: ptr("https://example.com/job-ep1")})

	job := model.PodcastTranscriptJob{
		EntryID: entryID, Status: "processing", Engine: "cloud", Step: "download_audio", Progress: 2,
		Language: "auto", Model: "whisper-1", Provider: "OpenAI", Token: "job-1",
	}
	claimed, err := repo.ClaimTranscriptJob(ctx, job)
	require.NoError(t, err)
	require.True(t, claimed)

	// 同一集正在跑时不能再起一个任务（带不同 token 也不行）。
	secondJob := job
	secondJob.Token = "job-2"
	second, err := repo.ClaimTranscriptJob(ctx, secondJob)
	require.NoError(t, err)
	require.False(t, second)

	require.NoError(t, repo.UpdateTranscriptJob(ctx, entryID, "job-1", "transcribe", 55))
	// 旧协程 token 不匹配时不能改进度。
	require.NoError(t, repo.UpdateTranscriptJob(ctx, entryID, "stale-token", "transcribe", 99))
	running, err := repo.GetTranscriptJob(ctx, entryID)
	require.NoError(t, err)
	require.NotNil(t, running)
	require.Equal(t, "transcribe", running.Step)
	require.Equal(t, 55, running.Progress)

	// 取消：任务行对外不可见；旧 token 既不能完成也不能失败。
	cancelled, err := repo.CancelTranscriptJob(ctx, entryID)
	require.NoError(t, err)
	require.True(t, cancelled)
	hiddenJob, err := repo.GetTranscriptJob(ctx, entryID)
	require.NoError(t, err)
	require.Nil(t, hiddenJob)
	staleTranscript := model.PodcastTranscript{
		EntryID: entryID, Source: "generated", Format: "asr", Language: "zh", Text: "旧协程", UpdatedAt: time.Now().UTC(),
	}
	require.ErrorIs(t, repo.CompleteTranscriptJob(ctx, staleTranscript, "job-1"), repository.ErrTranscriptJobNotActive)
	require.NoError(t, repo.FailTranscriptJob(ctx, entryID, "job-1", "late failure"))
	jobAfterCancel, err := repo.GetTranscriptJob(ctx, entryID)
	require.NoError(t, err)
	require.Nil(t, jobAfterCancel)

	// 取消后允许立即启动新任务，新 token 正常完成。
	claimed, err = repo.ClaimTranscriptJob(ctx, secondJob)
	require.NoError(t, err)
	require.True(t, claimed)
	transcript := model.PodcastTranscript{
		EntryID:   entryID,
		Source:    "generated",
		Format:    "asr",
		Language:  "zh",
		Text:      "第一句。第二句。",
		Segments:  []model.PodcastTranscriptSegment{{Start: 0, End: 1.5, Text: "第一句。"}, {Start: 1.5, End: 3, Text: "第二句。"}},
		Model:     "whisper-1",
		Provider:  "OpenAI",
		UpdatedAt: time.Now().UTC(),
	}
	require.NoError(t, repo.CompleteTranscriptJob(ctx, transcript, "job-2"))

	stored, err := repo.GetTranscript(ctx, entryID, "generated")
	require.NoError(t, err)
	require.NotNil(t, stored)
	require.Equal(t, "generated", stored.Source)
	require.Equal(t, "asr", stored.Format)
	require.Equal(t, "zh", stored.Language)
	require.Len(t, stored.Segments, 2)
	require.InDelta(t, 1.5, stored.Segments[1].Start, 0.001)

	jobAfter, err := repo.GetTranscriptJob(ctx, entryID)
	require.NoError(t, err)
	require.Nil(t, jobAfter)

	// 再保存一版订阅源字幕：两版共存，最后完成的版本成为当前版本，之后可手动切回。
	feedJob := job
	feedJob.Engine = "feed"
	feedJob.Token = "job-3"
	claimed, err = repo.ClaimTranscriptJob(ctx, feedJob)
	require.NoError(t, err)
	require.True(t, claimed)
	feedTranscript := model.PodcastTranscript{
		EntryID: entryID, Source: "feed", Format: "vtt", Language: "en", Text: "feed line",
		Segments: []model.PodcastTranscriptSegment{{Start: 0, End: 2, Text: "feed line"}}, UpdatedAt: time.Now().UTC(),
	}
	require.NoError(t, repo.CompleteTranscriptJob(ctx, feedTranscript, "job-3"))
	all, err := repo.ListTranscripts(ctx, entryID)
	require.NoError(t, err)
	require.Len(t, all, 2)
	activeSource, err := repo.GetActiveTranscriptSource(ctx, entryID)
	require.NoError(t, err)
	require.Equal(t, "feed", activeSource)
	require.NoError(t, repo.SetActiveTranscriptSource(ctx, entryID, "generated"))
	activeSource, err = repo.GetActiveTranscriptSource(ctx, entryID)
	require.NoError(t, err)
	require.Equal(t, "generated", activeSource)

	// 服务重启：遗留 processing 被标为 failed。
	staleJob := job
	staleJob.Token = "job-4"
	claimed, err = repo.ClaimTranscriptJob(ctx, staleJob)
	require.NoError(t, err)
	require.True(t, claimed)
	require.NoError(t, repo.FailStaleTranscriptJobs(ctx))
	failed, err := repo.GetTranscriptJob(ctx, entryID)
	require.NoError(t, err)
	require.NotNil(t, failed)
	require.Equal(t, "failed", failed.Status)
	require.Contains(t, failed.Error, "restart")

	// 失败行允许新任务覆盖。
	claimed, err = repo.ClaimTranscriptJob(ctx, staleJob)
	require.NoError(t, err)
	require.True(t, claimed)
	require.NoError(t, repo.FailTranscriptJob(ctx, entryID, "job-4", "upstream status 401"))
	failed, err = repo.GetTranscriptJob(ctx, entryID)
	require.NoError(t, err)
	require.NotNil(t, failed)
	require.Equal(t, "failed", failed.Status)
	require.Equal(t, "upstream status 401", failed.Error)
}

func TestPodcastTranscriptRepository_TranslationLifecycle(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPodcastTranscriptRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "播客", URL: "https://example.com/tr-feed", Type: "podcast"})
	entryID := testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: ptr("ep1"), URL: ptr("https://example.com/tr-ep1")})

	job := model.PodcastTranscriptTranslationJob{
		EntryID: entryID, Status: "processing", Source: "feed", TargetLang: "zh-CN",
		Mode: "polished", Step: "prepare_context", Progress: 2, Segments: []string{"已保存", ""}, Token: "tr-1",
	}
	claimed, err := repo.ClaimTranslationJob(ctx, job)
	require.NoError(t, err)
	require.True(t, claimed)
	second := job
	second.Token = "tr-2"
	claimed, err = repo.ClaimTranslationJob(ctx, second)
	require.NoError(t, err)
	require.False(t, claimed)

	require.NoError(t, repo.UpdateTranslationJob(ctx, entryID, "tr-1", "translate", 40, []string{"你好", ""}))
	require.NoError(t, repo.UpdateTranslationJob(ctx, entryID, "stale", "polish", 99, nil))
	running, err := repo.GetTranslationJob(ctx, entryID)
	require.NoError(t, err)
	require.NotNil(t, running)
	require.Equal(t, "translate", running.Step)
	require.Equal(t, 40, running.Progress)
	require.Equal(t, []string{"你好", ""}, running.Segments)

	cancelled, err := repo.CancelTranslationJob(ctx, entryID)
	require.NoError(t, err)
	require.True(t, cancelled)
	hidden, err := repo.GetTranslationJob(ctx, entryID)
	require.NoError(t, err)
	require.Nil(t, hidden)
	stale := model.PodcastTranscriptTranslation{
		EntryID: entryID, Source: "feed", TargetLang: "zh-CN", Mode: "polished",
		Segments: []string{"旧"}, Text: "旧", UpdatedAt: time.Now().UTC(),
	}
	require.ErrorIs(t, repo.CompleteTranslationJob(ctx, stale, "tr-1"), repository.ErrTranscriptJobNotActive)

	claimed, err = repo.ClaimTranslationJob(ctx, second)
	require.NoError(t, err)
	require.True(t, claimed)
	done := model.PodcastTranscriptTranslation{
		EntryID: entryID, Source: "feed", TargetLang: "zh-CN", Mode: "polished",
		Segments: []string{"你好。", "世界。"}, Text: "你好。\n世界。", Provider: "DeepSeek", Model: "deepseek-chat",
		UpdatedAt: time.Now().UTC(),
	}
	require.NoError(t, repo.CompleteTranslationJob(ctx, done, "tr-2"))
	gotJob, err := repo.GetTranslationJob(ctx, entryID)
	require.NoError(t, err)
	require.Nil(t, gotJob)
	got, err := repo.GetTranslation(ctx, entryID, "feed", "zh-CN", "polished")
	require.NoError(t, err)
	require.NotNil(t, got)
	require.Equal(t, []string{"你好。", "世界。"}, got.Segments)
	require.Equal(t, "DeepSeek", got.Provider)
	require.True(t, got.Complete)

	// 取消保存的未完成译文：complete=false，之后完成时同一主键覆盖为完整译文。
	partial := model.PodcastTranscriptTranslation{
		EntryID: entryID, Source: "feed", TargetLang: "zh-CN", Mode: "fast",
		Segments: []string{"半句", ""}, Text: "半句\n", Complete: false, UpdatedAt: time.Now().UTC(),
	}
	require.NoError(t, repo.SaveTranslation(ctx, partial))
	gotPartial, err := repo.GetTranslation(ctx, entryID, "feed", "zh-CN", "fast")
	require.NoError(t, err)
	require.NotNil(t, gotPartial)
	require.False(t, gotPartial.Complete)
	require.Equal(t, []string{"半句", ""}, gotPartial.Segments)
	list, err := repo.ListTranslations(ctx, entryID, "feed")
	require.NoError(t, err)
	require.Len(t, list, 2)
}
