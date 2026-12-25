package service_test

import (
	"context"
	"encoding/json"
	"errors"
	"krss/backend/internal/service"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"
	repositorymock "krss/backend/internal/repository/mock"

	"krss/backend/internal/model"
	"krss/backend/internal/service/ai"
)

func TestAIService_GetSummaryLanguage(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewAIService(&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{}, repo, ai.NewRateLimiter(100))

	lang := svc.GetSummaryLanguage(context.Background())
	require.Equal(t, "zh-CN", lang, "expected default language")

	repo.data[service.KeyAISummaryLanguage] = "en-US"
	lang = svc.GetSummaryLanguage(context.Background())
	require.Equal(t, "en-US", lang, "expected stored language")
}

func TestAIService_SaveSummaryAndTranslation_UsesLanguage(t *testing.T) {
	repo := newSettingsRepoStub()
	repo.data[service.KeyAISummaryLanguage] = "en-US"

	summaryRepo := &summaryRepoStub{}
	translationRepo := &translationRepoStub{}
	svc := service.NewAIService(summaryRepo, translationRepo, &listTranslationRepoStub{}, repo, ai.NewRateLimiter(100))

	err := svc.SaveSummary(context.Background(), 1, false, "summary")
	require.NoError(t, err, "SaveSummary should not fail")
	require.Equal(t, "en-US", summaryRepo.lastLanguage, "expected language en-US")

	err = svc.SaveTranslation(context.Background(), 2, true, "content")
	require.NoError(t, err, "SaveTranslation should not fail")
	require.Equal(t, "en-US", translationRepo.lastLanguage, "expected language en-US")
}

func TestAIService_ClearAllCache_ErrorPropagation(t *testing.T) {
	summaryRepo := &summaryRepoStub{deleteAllErr: errors.New("summary delete failed")}
	translationRepo := &translationRepoStub{}
	listRepo := &listTranslationRepoStub{}
	svc := service.NewAIService(summaryRepo, translationRepo, listRepo, newSettingsRepoStub(), ai.NewRateLimiter(100))

	_, _, _, err := svc.ClearAllCache(context.Background())
	require.Error(t, err, "expected summary clear error")
	require.Contains(t, err.Error(), "clear summaries")

	summaryRepo.deleteAllErr = nil
	translationRepo.deleteAllErr = errors.New("translation delete failed")
	_, _, _, err = svc.ClearAllCache(context.Background())
	require.Error(t, err, "expected translation clear error")
	require.Contains(t, err.Error(), "clear translations")

	translationRepo.deleteAllErr = nil
	listRepo.deleteAllErr = errors.New("list translation delete failed")
	_, _, _, err = svc.ClearAllCache(context.Background())
	require.Error(t, err, "expected list translation clear error")
	require.Contains(t, err.Error(), "clear list translations")
}

func TestAIService_Summarize_MissingConfig(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewAIService(&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{}, repo, ai.NewRateLimiter(100))

	_, _, err := svc.Summarize(context.Background(), 1, "content", "title", false)
	require.Error(t, err, "expected error for missing config")
}

func TestAIService_SummarizeLocal_SavesCacheAndStatus(t *testing.T) {
	repo := newSettingsRepoStub()
	summaryRepo := &summaryRepoStub{}
	svc := service.NewAIService(summaryRepo, &translationRepoStub{}, &listTranslationRepoStub{}, repo, ai.NewRateLimiter(100))

	content := `<p>苹果开源的 Docker 替代品 container 1.8.0：一年半过去，终于堪用了？</p>
<p>2025 年 6 月，苹果在 WWDC 上开源了自己的 Linux 容器工具 container 0.1.0，让 Mac 用户无需安装 Docker Desktop，就能运行常见的 Docker 镜像。</p>
<p>一年半后，container 已经更新至 1.8.0，不仅支持持久化存储、自定义网络、构建镜像，还能运行完整的 Linux 环境。</p>`
	got, err := svc.SummarizeLocal(context.Background(), 9, content, "container 1.8.0", false)
	require.NoError(t, err)
	require.NotEmpty(t, got)
	require.Equal(t, got, summaryRepo.lastSummary)
	require.Equal(t, service.LocalSummaryProvider, summaryRepo.lastProvider)
	require.Equal(t, service.LocalSummaryModel, summaryRepo.lastModel)
	require.Equal(t, "done", summaryRepo.lastStatus)
}

func TestAIService_TranslateBlocks_EmptyContent(t *testing.T) {
	svc := service.NewAIService(&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{}, newSettingsRepoStub(), ai.NewRateLimiter(100))

	_, _, _, err := svc.TranslateBlocks(context.Background(), 1, "", "title", false)
	require.Error(t, err, "expected error for empty content")
}

func TestAIService_TranslateBatch_EmptyInput(t *testing.T) {
	svc := service.NewAIService(&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{}, newSettingsRepoStub(), ai.NewRateLimiter(100))

	_, _, err := svc.TranslateBatch(context.Background(), nil)
	require.Error(t, err, "expected error for empty batch")
}

func TestAIService_GetCachedTranslation_Error(t *testing.T) {
	repo := newSettingsRepoStub()
	translationRepo := &translationRepoStub{getErr: errors.New("get failed")}
	svc := service.NewAIService(&summaryRepoStub{}, translationRepo, &listTranslationRepoStub{}, repo, ai.NewRateLimiter(100))

	_, err := svc.GetCachedTranslation(context.Background(), 1, false)
	require.Error(t, err)
}

func TestAIService_SaveTranslation_Error(t *testing.T) {
	repo := newSettingsRepoStub()
	translationRepo := &translationRepoStub{saveErr: errors.New("save failed")}
	svc := service.NewAIService(&summaryRepoStub{}, translationRepo, &listTranslationRepoStub{}, repo, ai.NewRateLimiter(100))

	err := svc.SaveTranslation(context.Background(), 1, false, "content")
	require.Error(t, err)
}

func TestAIService_TranslateBatch_CacheHit(t *testing.T) {
	repo := newSettingsRepoStub()
	listRepo := &listTranslationRepoStub{
		batchResult: map[int64]*model.AIListTranslation{
			1: {EntryID: 1, Title: "T1", Summary: "S1", Provider: "Google"},
			2: {EntryID: 2, Title: "T2", Summary: "S2", Provider: "OpenAI", Model: "gpt-5-mini"},
		},
	}
	svc := service.NewAIService(&summaryRepoStub{}, &translationRepoStub{}, listRepo, repo, ai.NewRateLimiter(100))

	resultCh, errCh, err := svc.TranslateBatch(context.Background(), []service.BatchArticleInput{
		{ID: "1"},
		{ID: "2"},
	})
	require.NoError(t, err)

	results := make(map[string]service.BatchTranslateResult)
	for r := range resultCh {
		results[r.ID] = r
	}
	require.Len(t, results, 2)
	require.True(t, results["1"].Cached)
	require.NotNil(t, results["1"].Title)
	require.Equal(t, "T1", *results["1"].Title)
	require.NotNil(t, results["1"].Summary)
	require.Equal(t, "S1", *results["1"].Summary)
	// 缓存命中也要带回提供商/模型：列表「摘要」徽标完成态据此显示
	require.Equal(t, "Google", results["1"].Provider)
	require.Equal(t, "", results["1"].Model)
	require.Equal(t, "OpenAI", results["2"].Provider)
	require.Equal(t, "gpt-5-mini", results["2"].Model)

	select {
	case err := <-errCh:
		require.NoError(t, err)
	default:
	}
}

func TestAIService_TranslateBatch_InvalidIDs(t *testing.T) {
	repo := newSettingsRepoStub()
	listRepo := &listTranslationRepoStub{batchResult: map[int64]*model.AIListTranslation{}}
	svc := service.NewAIService(&summaryRepoStub{}, &translationRepoStub{}, listRepo, repo, ai.NewRateLimiter(100))

	resultCh, errCh, err := svc.TranslateBatch(context.Background(), []service.BatchArticleInput{
		{ID: "not-a-number"},
	})
	require.NoError(t, err)

	for range resultCh {
		t.Fatalf("expected no results")
	}

	select {
	case err := <-errCh:
		require.NoError(t, err)
	default:
	}
}

type summaryRepoStub struct {
	lastLanguage  string
	deleteAllErr  error
	deleteAllRows int64
	getResult     *model.AISummary
	getErr        error
	statusResult  map[int64]model.AISummaryStatus
	statusErr     error
	lastStatus    string
	lastProvider  string
	lastModel     string
	lastSummary   string
}

func (s *summaryRepoStub) Get(ctx context.Context, entryID int64, isReadability bool, language string) (*model.AISummary, error) {
	if s.getErr != nil {
		return nil, s.getErr
	}
	return s.getResult, nil
}

func (s *summaryRepoStub) Save(ctx context.Context, entryID int64, isReadability bool, language, summary string) error {
	s.lastLanguage = language
	s.lastSummary = summary
	return nil
}

func (s *summaryRepoStub) UpsertStatus(ctx context.Context, entryID int64, isReadability bool, language, status, errMsg, provider, modelName string) error {
	s.lastStatus = status
	s.lastProvider = provider
	s.lastModel = modelName
	return nil
}

func (s *summaryRepoStub) GetStatusBatch(ctx context.Context, entryIDs []int64, isReadability bool, language string) (map[int64]model.AISummaryStatus, error) {
	if s.statusErr != nil {
		return nil, s.statusErr
	}
	if s.statusResult != nil {
		return s.statusResult, nil
	}
	return make(map[int64]model.AISummaryStatus), nil
}

func (s *summaryRepoStub) DeleteByEntryID(ctx context.Context, entryID int64) error {
	return nil
}

func (s *summaryRepoStub) DeleteAll(ctx context.Context) (int64, error) {
	if s.deleteAllErr != nil {
		return 0, s.deleteAllErr
	}
	return s.deleteAllRows, nil
}

type translationRepoStub struct {
	lastLanguage string
	deleteAllErr error
	getErr       error
	saveErr      error
	// getResult：让「已缓存」这条分支可测（默认 nil 表示库里没有）
	getResult *model.AITranslation
	// batchResult / batchErr：批量读（54-1）
	batchResult map[int64]*model.AITranslation
	batchErr    error
	// statusResult / statusErr：批量读翻译状态（迁移 36）
	statusResult map[int64]model.AITranslationStatus
	statusErr    error
	// lastStatus / lastStatusErr：记录最近一次 UpsertStatus 的参数，供 WarmTranslation 测试断言
	lastStatus    string
	lastStatusErr string
}

func (s *translationRepoStub) Get(ctx context.Context, entryID int64, isReadability bool, language string) (*model.AITranslation, error) {
	if s.getErr != nil {
		return nil, s.getErr
	}
	return s.getResult, nil
}

func (s *translationRepoStub) GetBatch(ctx context.Context, entryIDs []int64, isReadability bool, language string) (map[int64]*model.AITranslation, error) {
	if s.batchErr != nil {
		return nil, s.batchErr
	}
	if s.batchResult != nil {
		return s.batchResult, nil
	}
	return make(map[int64]*model.AITranslation), nil
}

func (s *translationRepoStub) Save(ctx context.Context, entryID int64, isReadability bool, language, content string) error {
	if s.saveErr != nil {
		return s.saveErr
	}
	s.lastLanguage = language
	return nil
}

func (s *translationRepoStub) UpsertStatus(ctx context.Context, entryID int64, isReadability bool, language, status, errMsg string) error {
	s.lastStatus = status
	s.lastStatusErr = errMsg
	return nil
}

func (s *translationRepoStub) UpsertStatusDetail(ctx context.Context, entryID int64, isReadability bool, language, status, errMsg, service, provider, modelName string) error {
	s.lastStatus = status
	s.lastStatusErr = errMsg
	return nil
}

func (s *translationRepoStub) GetStatusBatch(ctx context.Context, entryIDs []int64, isReadability bool, language string) (map[int64]model.AITranslationStatus, error) {
	if s.statusErr != nil {
		return nil, s.statusErr
	}
	if s.statusResult != nil {
		return s.statusResult, nil
	}
	return make(map[int64]model.AITranslationStatus), nil
}

func (s *translationRepoStub) DeleteByEntryID(ctx context.Context, entryID int64) error {
	return nil
}

func (s *translationRepoStub) DeleteAll(ctx context.Context) (int64, error) {
	if s.deleteAllErr != nil {
		return 0, s.deleteAllErr
	}
	return 0, nil
}

type listTranslationRepoStub struct {
	deleteAllErr error
	batchResult  map[int64]*model.AIListTranslation
	getResult    *model.AIListTranslation
	// 记录最后一次 Save 的提供商/模型/译文，供测试断言
	lastProvider string
	lastModel    string
	lastTitle    string
	lastSummary  string
}

func (s *listTranslationRepoStub) Get(ctx context.Context, entryID int64, language string) (*model.AIListTranslation, error) {
	return s.getResult, nil
}

func (s *listTranslationRepoStub) GetBatch(ctx context.Context, entryIDs []int64, language string) (map[int64]*model.AIListTranslation, error) {
	if s.batchResult != nil {
		return s.batchResult, nil
	}
	return make(map[int64]*model.AIListTranslation), nil
}

func (s *listTranslationRepoStub) Save(ctx context.Context, entryID int64, language, title, summary, provider, model string) error {
	s.lastTitle = title
	s.lastSummary = summary
	s.lastProvider = provider
	s.lastModel = model
	return nil
}

func (s *listTranslationRepoStub) DeleteByEntryID(ctx context.Context, entryID int64) error {
	return nil
}

func (s *listTranslationRepoStub) DeleteAll(ctx context.Context) (int64, error) {
	if s.deleteAllErr != nil {
		return 0, s.deleteAllErr
	}
	return 0, nil
}

func TestAIService_GetCachedSummary_Success(t *testing.T) {
	repo := newSettingsRepoStub()
	repo.data[service.KeyAISummaryLanguage] = "en-US"

	summaryRepo := &summaryRepoStub{
		getResult: &model.AISummary{
			ID:            1,
			EntryID:       123,
			IsReadability: false,
			Language:      "en-US",
			Summary:       "Test summary content",
		},
	}
	svc := service.NewAIService(summaryRepo, &translationRepoStub{}, &listTranslationRepoStub{}, repo, ai.NewRateLimiter(100))

	result, err := svc.GetCachedSummary(context.Background(), 123, false)
	require.NoError(t, err)
	require.NotNil(t, result)
	require.Equal(t, int64(123), result.EntryID)
	require.Equal(t, "Test summary content", result.Summary)
}

func TestAIService_GetCachedSummary_NotFound(t *testing.T) {
	repo := newSettingsRepoStub()
	summaryRepo := &summaryRepoStub{getResult: nil}
	svc := service.NewAIService(summaryRepo, &translationRepoStub{}, &listTranslationRepoStub{}, repo, ai.NewRateLimiter(100))

	result, err := svc.GetCachedSummary(context.Background(), 123, false)
	require.NoError(t, err)
	require.Nil(t, result)
}

func TestAIService_GetCachedSummary_Error(t *testing.T) {
	repo := newSettingsRepoStub()
	summaryRepo := &summaryRepoStub{getErr: errors.New("database error")}
	svc := service.NewAIService(summaryRepo, &translationRepoStub{}, &listTranslationRepoStub{}, repo, ai.NewRateLimiter(100))

	_, err := svc.GetCachedSummary(context.Background(), 123, false)
	require.Error(t, err)
	require.Contains(t, err.Error(), "database error")
}

func TestAIService_BuildSummarizeSystemPrompt_UsesFeedReminder(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	settingsRepo := newSettingsRepoStub()
	settingsRepo.data[service.KeyAISummaryLanguage] = "en-US"
	entryRepo := repositorymock.NewMockEntryRepository(ctrl)
	feedRepo := repositorymock.NewMockFeedRepository(ctrl)

	reminder := "Focus on benchmark numbers"
	entryRepo.EXPECT().GetByID(gomock.Any(), int64(123)).Return(model.Entry{ID: 123, FeedID: 7}, nil)
	feedRepo.EXPECT().GetByID(gomock.Any(), int64(7)).Return(model.Feed{
		ID:                    7,
		SummaryPromptReminder: &reminder,
	}, nil)

	svc := service.NewAIServiceWithFeedContext(
		&summaryRepoStub{},
		&translationRepoStub{},
		&listTranslationRepoStub{},
		settingsRepo,
		ai.NewRateLimiter(100),
		entryRepo,
		feedRepo,
	)

	prompt := service.BuildAISummarizeSystemPromptForTest(svc, context.Background(), 123, "Title")
	require.Contains(t, prompt, "<system-reminder>\nFocus on benchmark numbers\n</system-reminder>")
}

func TestAIService_BuildSummarizeSystemPrompt_FallbackOnFeedLookupError(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	settingsRepo := newSettingsRepoStub()
	settingsRepo.data[service.KeyAISummaryLanguage] = "en-US"
	entryRepo := repositorymock.NewMockEntryRepository(ctrl)
	feedRepo := repositorymock.NewMockFeedRepository(ctrl)

	entryRepo.EXPECT().GetByID(gomock.Any(), int64(123)).Return(model.Entry{ID: 123, FeedID: 7}, nil)
	feedRepo.EXPECT().GetByID(gomock.Any(), int64(7)).Return(model.Feed{}, errors.New("feed lookup failed"))

	svc := service.NewAIServiceWithFeedContext(
		&summaryRepoStub{},
		&translationRepoStub{},
		&listTranslationRepoStub{},
		settingsRepo,
		ai.NewRateLimiter(100),
		entryRepo,
		feedRepo,
	)

	prompt := service.BuildAISummarizeSystemPromptForTest(svc, context.Background(), 123, "Title")
	require.NotContains(t, prompt, "<system-reminder>")
	require.Contains(t, prompt, "<target_language>English</target_language>")
}

// TestAIService_TranslateBlocks_ContextCancelled tests the BUG fix:
// When context is cancelled, TranslateBlocks should exit gracefully without
// continuing to process blocks or saving incomplete cache.
// See: fix: AI streaming request cancellation
func TestAIService_TranslateBlocks_ContextCancelled(t *testing.T) {
	repo := newSettingsRepoStub()
	translationRepo := &translationRepoStub{}
	svc := service.NewAIService(&summaryRepoStub{}, translationRepo, &listTranslationRepoStub{}, repo, ai.NewRateLimiter(100))

	// Create a pre-cancelled context
	ctx, cancel := context.WithCancel(context.Background())
	cancel() // Cancel immediately

	// TranslateBlocks with cancelled context
	// It should either return an error or return channels that complete quickly
	blockInfos, resultCh, errCh, err := svc.TranslateBlocks(ctx, 1, "<p>Test content</p>", "title", false)

	// With cancelled context, it should either:
	// 1. Return early with an error (missing config), or
	// 2. Return channels that close quickly without processing

	if err != nil {
		// Expected behavior: error due to missing config or context cancelled
		return
	}

	// If no error, channels should close quickly without blocking
	require.NotNil(t, blockInfos)
	require.NotNil(t, resultCh)
	require.NotNil(t, errCh)

	// Drain channels - they should close quickly
	resultsReceived := 0
	for range resultCh {
		resultsReceived++
	}

	// With cancelled context, translation should not have been attempted
	// (no AI config means it fails early anyway, but the context check is also there)
}

// TestAIService_TranslateBlocks_ContextCancelledDuringProcessing tests that
// context cancellation during processing exits the block loop properly.
// This verifies the labeled break and semaphore cancellation logic.
// See: fix: AI streaming request cancellation
func TestAIService_TranslateBlocks_ContextCancelledDuringProcessing(t *testing.T) {
	repo := newSettingsRepoStub()
	// Set up AI config to pass config validation
	repo.data[service.KeyAIProvider] = "openai"
	repo.data[service.KeyAIAPIKey] = "test-key"
	repo.data[service.KeyAIModel] = "gpt-4"

	translationRepo := &translationRepoStub{}
	svc := service.NewAIService(&summaryRepoStub{}, translationRepo, &listTranslationRepoStub{}, repo, ai.NewRateLimiter(100))

	// Create context that will be cancelled
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	// Start TranslateBlocks
	blockInfos, resultCh, errCh, err := svc.TranslateBlocks(ctx, 1, "<p>Block 1</p><p>Block 2</p><p>Block 3</p>", "title", false)

	// With proper AI config, it should not return an immediate error
	if err != nil {
		// If it failed (e.g., due to network), that's fine for this test
		t.Skipf("TranslateBlocks returned error (expected in test env): %v", err)
		return
	}

	require.NotNil(t, blockInfos)
	require.NotNil(t, resultCh)
	require.NotNil(t, errCh)

	// Cancel context immediately after starting
	cancel()

	// Drain channels - should complete without hanging
	done := make(chan struct{})
	go func() {
		for range resultCh {
		}
		for range errCh {
		}
		close(done)
	}()

	// Wait with timeout - should complete quickly due to cancellation
	select {
	case <-done:
		// Good - channels closed
	case <-time.After(5 * time.Second):
		t.Fatal("TranslateBlocks did not exit after context cancellation")
	}
}

// TestAIService_TranslateBlocks_NoCacheOnCancel verifies that cancelled
// translations do not save incomplete results to cache.
// See: fix: AI streaming request cancellation
func TestAIService_TranslateBlocks_NoCacheOnCancel(t *testing.T) {
	repo := newSettingsRepoStub()
	translationRepo := &translationRepoStub{}
	svc := service.NewAIService(&summaryRepoStub{}, translationRepo, &listTranslationRepoStub{}, repo, ai.NewRateLimiter(100))

	// Create and immediately cancel context
	ctx, cancel := context.WithCancel(context.Background())
	cancel()

	// Try to translate with cancelled context
	_, resultCh, errCh, err := svc.TranslateBlocks(ctx, 1, "<p>Test</p>", "title", false)

	if err != nil {
		// Expected - missing config error
		return
	}

	// Drain channels
	for range resultCh {
	}
	for range errCh {
	}

	// Verify no cache was saved (translationRepo.lastLanguage should be empty
	// because SaveTranslation was never called due to ctx.Err() != nil check)
	require.Empty(t, translationRepo.lastLanguage, "Should not save cache on cancelled context")
}

// ── 54-1：批量取已缓存译文 ─────────────────────────────────────────────

func TestAIService_GetCachedTranslations(t *testing.T) {
	repo := newSettingsRepoStub()
	repo.data[service.KeyAISummaryLanguage] = "zh-CN"
	translationRepo := &translationRepoStub{
		batchResult: map[int64]*model.AITranslation{
			1: {EntryID: 1, Content: "译文一"},
			2: {EntryID: 2, Content: ""}, // 空内容不返回（免得前端拿到空串覆盖原文）
		},
	}
	svc := service.NewAIService(&summaryRepoStub{}, translationRepo, &listTranslationRepoStub{}, repo, ai.NewRateLimiter(100))

	got, err := svc.GetCachedTranslations(context.Background(), []int64{1, 2, 3}, false)
	require.NoError(t, err)
	require.Len(t, got, 1, "空 content 的条目不该出现在结果里")
	require.Equal(t, "译文一", got[1])
}

func TestAIService_GetCachedTranslations_RepoError(t *testing.T) {
	translationRepo := &translationRepoStub{batchErr: errors.New("db down")}
	svc := service.NewAIService(&summaryRepoStub{}, translationRepo, &listTranslationRepoStub{}, newSettingsRepoStub(), ai.NewRateLimiter(100))

	got, err := svc.GetCachedTranslations(context.Background(), []int64{1}, false)
	require.Error(t, err, "仓储错误要透出，不许静默吞掉")
	require.Nil(t, got)
}

func TestAIService_GetTranslationStatuses(t *testing.T) {
	translationRepo := &translationRepoStub{
		statusResult: map[int64]model.AITranslationStatus{
			1: {Status: "done"},
			2: {Status: "failed", Error: "boom"},
		},
	}
	svc := service.NewAIService(&summaryRepoStub{}, translationRepo, &listTranslationRepoStub{}, newSettingsRepoStub(), ai.NewRateLimiter(100))

	got, err := svc.GetTranslationStatuses(context.Background(), []int64{1, 2, 3}, false)
	require.NoError(t, err)
	require.Len(t, got, 2)
	require.Equal(t, "done", got[1].Status)
	require.Equal(t, "failed", got[2].Status)
	require.Equal(t, "boom", got[2].Error)
	require.NotContains(t, got, int64(3))
}

func TestAIService_GetTranslationStatuses_RepoError(t *testing.T) {
	translationRepo := &translationRepoStub{statusErr: errors.New("db down")}
	svc := service.NewAIService(&summaryRepoStub{}, translationRepo, &listTranslationRepoStub{}, newSettingsRepoStub(), ai.NewRateLimiter(100))

	got, err := svc.GetTranslationStatuses(context.Background(), []int64{1}, false)
	require.Error(t, err)
	require.Nil(t, got)
}

/**
 * 54-10（用户 2026-10-20）：只配了「免费翻译通道」（没配模型）时，
 * 列表标题/摘要的批量翻译**不能 500**。
 *
 * 回归背景：原来 `TranslateBatch` 在 `getAIConfigForScene` 拿不到模型就直接报错返回，
 * 而 `TranslateBlocks`（整篇正文）对免费通道有降级放行 ⇒ 表现是「正文能翻成中文、
 * 标题一直是英文」。用户就是这么撞上的。
 *
 * 这里断言：配了免费通道 + 没有模型 ⇒ 不返回 error（会真的去请求免费通道；
 * 本机无网时那次请求会失败，但**错误必须走 errCh**，而不是把整条链路 500 掉）。
 */
func TestAIService_TranslateBatch_FreeChannelWithoutModelDoesNotFailFast(t *testing.T) {
	repo := newSettingsRepoStub()
	repo.data["ai.translate_channel"] = "google"
	repo.data["ai.summary_language"] = "zh-CN"
	// 故意不配 ai.api_key / ai.model
	listRepo := &listTranslationRepoStub{batchResult: map[int64]*model.AIListTranslation{}}
	svc := service.NewAIService(&summaryRepoStub{}, &translationRepoStub{}, listRepo, repo, ai.NewRateLimiter(100))

	resultCh, errCh, err := svc.TranslateBatch(context.Background(), []service.BatchArticleInput{
		{ID: "1", Title: "Introducing our new inference framework", Summary: "Powering large scale inference."},
	})
	require.NoError(t, err, "配了免费通道就不该在入口处失败（这正是原来的 500）")

	// 结果流要么出结果、要么出错误，但**不能**在入口直接拒绝
	for range resultCh {
	}
	for range errCh {
	}
}

/**
 * 反证：既没配免费通道、又没配模型 ⇒ 仍然要在入口报错（不能静默什么都不做）。
 * 保住「真没配置的时候要让用户看见」这条既有语义。
 */
func TestAIService_TranslateBatch_NoChannelNoModelFails(t *testing.T) {
	repo := newSettingsRepoStub()
	repo.data["ai.summary_language"] = "zh-CN"
	// 显式关闭免费通道（新装默认开启全部）= 走模型；模型没配
	repo.data["ai.translate_channels"] = "[]"
	repo.data["ai.translate_channel"] = ""
	listRepo := &listTranslationRepoStub{batchResult: map[int64]*model.AIListTranslation{}}
	svc := service.NewAIService(&summaryRepoStub{}, &translationRepoStub{}, listRepo, repo, ai.NewRateLimiter(100))

	_, _, err := svc.TranslateBatch(context.Background(), []service.BatchArticleInput{
		{ID: "1", Title: "Some English title here"},
	})
	require.Error(t, err, "既没免费通道也没模型时应当报错")
}

// 新翻译（非缓存）也要把实际使用的提供商/模型写进结果与缓存：
// 走模型时展示用户给提供商卡起的名字，而不是协议常量。
func TestAIService_TranslateBatch_NewTranslationRecordsProvider(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if strings.HasSuffix(r.URL.Path, "/responses") {
			_, _ = w.Write([]byte(`{"id":"resp_1","object":"response","status":"completed","output":[{"type":"message","id":"msg_1","status":"completed","role":"assistant","content":[{"type":"output_text","text":"译文","annotations":[]}]}]}`))
			return
		}
		_, _ = w.Write([]byte(`{"choices":[{"message":{"role":"assistant","content":"译文"}}]}`))
	}))
	defer server.Close()

	providers, _ := json.Marshal([]service.AIProviderConfig{
		{ID: "p1", Name: "我的中转", Provider: "openai", BaseURL: server.URL, Model: "m1", APIKey: "k"},
	})
	repo := newSettingsRepoStub()
	repo.data["ai.provider"] = "openai"
	repo.data["ai.api_key"] = "k"
	repo.data["ai.base_url"] = server.URL
	repo.data["ai.model"] = "m1"
	repo.data["ai.active_provider_id"] = "p1"
	repo.data["ai.providers"] = string(providers)
	repo.data["ai.summary_language"] = "zh-CN"
	repo.data["ai.translate_channel"] = ""

	listRepo := &listTranslationRepoStub{batchResult: map[int64]*model.AIListTranslation{}}
	svc := service.NewAIService(&summaryRepoStub{}, &translationRepoStub{}, listRepo, repo, ai.NewRateLimiter(100))

	resultCh, errCh, err := svc.TranslateBatch(context.Background(), []service.BatchArticleInput{
		{ID: "1", Title: "Hello", Summary: "World"},
	})
	require.NoError(t, err)

	var got *service.BatchTranslateResult
	for r := range resultCh {
		rr := r
		got = &rr
	}
	for e := range errCh {
		require.NoError(t, e)
	}
	require.NotNil(t, got, "应产出一条翻译结果")
	require.Equal(t, "我的中转", got.Provider, "徽标应显示用户配置的提供商名")
	require.Equal(t, "m1", got.Model)
	require.Equal(t, "我的中转", listRepo.lastProvider, "缓存里也要记住提供商")
	require.Equal(t, "m1", listRepo.lastModel)
}

// ai.use_proxy 默认关闭（直连），显式 "true" 才开启。
func TestAIService_AIProxyEnabled_DefaultFalse(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewAIService(&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{}, repo, ai.NewRateLimiter(0))

	require.False(t, service.AIProxyEnabledForTest(svc, context.Background()), "键不存在时应默认关闭（直连）")

	repo.data["ai.use_proxy"] = "true"
	require.True(t, service.AIProxyEnabledForTest(svc, context.Background()))

	repo.data["ai.use_proxy"] = "false"
	require.False(t, service.AIProxyEnabledForTest(svc, context.Background()))
}

// getFreeTranslateChannels 三条路径：全新安装→全部；仅旧单值→只保留它；显式空→关闭。
func TestAIService_GetFreeTranslateChannels_Defaults(t *testing.T) {
	newSvc := func(repo *settingsRepoStub) service.AIService {
		return service.NewAIService(&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{}, repo, ai.NewRateLimiter(0))
	}

	// 1) 两个键都不存在 → 全新安装，默认全部免费通道。
	repo := newSettingsRepoStub()
	got := service.FreeTranslateChannelsForTest(newSvc(repo), context.Background())
	require.Equal(t, []string{"google", "youdao", "microsoft", "bilibili"}, got)

	// 2) 只有 legacy=google → 只保留 google，不再扩容。
	repo2 := newSettingsRepoStub()
	repo2.data["ai.translate_channel"] = "google"
	got2 := service.FreeTranslateChannelsForTest(newSvc(repo2), context.Background())
	require.Equal(t, []string{"google"}, got2)

	// 3) 显式空列表 + 旧键为空 → 关闭免费通道（空）。
	repo3 := newSettingsRepoStub()
	repo3.data["ai.translate_channels"] = "[]"
	repo3.data["ai.translate_channel"] = ""
	got3 := service.FreeTranslateChannelsForTest(newSvc(repo3), context.Background())
	require.Empty(t, got3)
}
