package service

import (
	"context"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/pkg/network"
)

type translationServiceStubAI struct {
	AIService
	mu          sync.Mutex
	received    []PodcastSubtitleTranslationRequest
	firstSignal chan struct{}
	once        sync.Once
}

func (s *translationServiceStubAI) PodcastTranslationCapabilities(ctx context.Context) (bool, bool, string) {
	return true, true, ""
}

func (s *translationServiceStubAI) TranslatePodcastSubtitles(
	ctx context.Context,
	req PodcastSubtitleTranslationRequest,
	onProgress func(PodcastSubtitleTranslationProgress),
) (*PodcastSubtitleTranslationResult, error) {
	existing := append([]string(nil), req.Existing...)
	s.mu.Lock()
	s.received = append(s.received, PodcastSubtitleTranslationRequest{Existing: existing, TargetLang: req.TargetLang, Mode: req.Mode})
	call := len(s.received)
	s.mu.Unlock()

	switch call {
	case 1:
		onProgress(PodcastSubtitleTranslationProgress{
			Step: "translate", Done: 1, Total: len(req.Segments),
			Segments: []string{"你好", ""},
		})
		s.once.Do(func() { close(s.firstSignal) })
		<-ctx.Done()
		return nil, ctx.Err()
	default:
		segments := make([]string, len(req.Segments))
		copy(segments, existing)
		for i := range segments {
			if segments[i] == "" {
				segments[i] = "世界"
			}
		}
		onProgress(PodcastSubtitleTranslationProgress{
			Step: "translate", Done: len(req.Segments), Total: len(req.Segments), Segments: segments,
		})
		return &PodcastSubtitleTranslationResult{Segments: segments, Provider: "fake"}, nil
	}
}

func seedTranslationTranscript(t *testing.T, repo repository.PodcastTranscriptRepository, entryID int64) {
	t.Helper()
	ctx := context.Background()
	claim := model.PodcastTranscriptJob{EntryID: entryID, Status: "processing", Engine: "feed", Token: "seed-transcript"}
	claimed, err := repo.ClaimTranscriptJob(ctx, claim)
	require.NoError(t, err)
	require.True(t, claimed)
	require.NoError(t, repo.CompleteTranscriptJob(ctx, model.PodcastTranscript{
		EntryID: entryID, Source: "feed", Format: "vtt", Language: "en", Text: "Hello\nWorld",
		Segments: []model.PodcastTranscriptSegment{
			{Start: 0, End: 1, Text: "Hello"},
			{Start: 1, End: 2, Text: "World"},
		},
		UpdatedAt: time.Now().UTC(),
	}, claim.Token))
}

func TestPodcastTranslationService_RealtimeProgressCancelSaveAndResume(t *testing.T) {
	db := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(db)
	feedRepo := repository.NewFeedRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	transcriptRepo := repository.NewPodcastTranscriptRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "Translate", URL: "https://example.com/translate-feed", Type: "podcast"})
	entryID := testutil.SeedEntry(t, db, model.Entry{FeedID: feedID, Title: strPtr("ep"), URL: strPtr("https://example.com/translate-ep")})
	seedTranslationTranscript(t, transcriptRepo, entryID)

	stub := &translationServiceStubAI{firstSignal: make(chan struct{})}
	svc := NewPodcastTranscriptService(transcriptRepo, entryRepo, feedRepo, settingsRepo,
		network.NewClientFactoryForTest(nil), t.TempDir()).(*podcastTranscriptService)
	svc.ai = stub

	job, err := svc.StartTranslation(ctx, entryID, TranscriptTranslationRequest{TargetLang: "zh-CN", Mode: "fast"})
	require.NoError(t, err)
	require.Equal(t, "processing", job.Status)

	// 1. 任务进行中：进度回调里的已译片段写入任务行，前端轮询即可实时显示。
	select {
	case <-stub.firstSignal:
	case <-time.After(2 * time.Second):
		t.Fatal("translation progress callback not received")
	}
	running, err := transcriptRepo.GetTranslationJob(ctx, entryID)
	require.NoError(t, err)
	require.NotNil(t, running)
	require.Equal(t, []string{"你好", ""}, running.Segments)

	// 2. 取消并保存：已译部分落成 complete=false 的未完成译文，任务消失。
	status, err := svc.CancelTranslation(ctx, entryID, true)
	require.NoError(t, err)
	require.Nil(t, status.TranslationJob)
	require.Len(t, status.Translations, 1)
	partial := status.Translations[0]
	require.Equal(t, "fast", partial.Mode)
	require.False(t, partial.Complete)
	require.Equal(t, []string{"你好", ""}, partial.Segments)

	// 3. 再次开始翻译：续翻请求带上已保存译文，跳过已译句，完成后 complete=true。
	job2, err := svc.StartTranslation(ctx, entryID, TranscriptTranslationRequest{TargetLang: "zh-CN", Mode: "fast"})
	require.NoError(t, err)
	require.NotNil(t, job2)
	require.Eventually(t, func() bool {
		saved, getErr := transcriptRepo.GetTranslation(ctx, entryID, "feed", "zh-CN", "fast")
		return getErr == nil && saved != nil && saved.Complete
	}, 2*time.Second, 20*time.Millisecond)
	saved, err := transcriptRepo.GetTranslation(ctx, entryID, "feed", "zh-CN", "fast")
	require.NoError(t, err)
	require.Equal(t, []string{"你好", "世界"}, saved.Segments)

	stub.mu.Lock()
	defer stub.mu.Unlock()
	require.Len(t, stub.received, 2)
	require.Equal(t, []string{"", ""}, stub.received[0].Existing)
	require.Equal(t, []string{"你好", ""}, stub.received[1].Existing)
}
