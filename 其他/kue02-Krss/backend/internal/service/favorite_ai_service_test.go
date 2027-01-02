package service_test

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

type fakeFavoriteAI struct {
	language   string
	modelName  string
	complete   func(ctx context.Context, systemPrompt, content string) (string, error)
	calls      int
	lastInput  string
}

func (f *fakeFavoriteAI) Complete(_ context.Context, systemPrompt, content string) (string, error) {
	f.calls++
	f.lastInput = content
	return f.complete(context.Background(), systemPrompt, content)
}

func (f *fakeFavoriteAI) GetSummaryLanguage(context.Context) string { return f.language }

func (f *fakeFavoriteAI) ModelName(context.Context) string { return f.modelName }

func newFavoriteAIService(t *testing.T, ai *fakeFavoriteAI) (service.FavoriteService, repository.FavoriteAIRepository, repository.FavoriteRepository) {
	t.Helper()
	db := testutil.NewTestDB(t)
	favRepo := repository.NewFavoriteRepository(db)
	aiRepo := repository.NewFavoriteAIRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	creds := service.NewSiteCredentialService(settingsRepo)
	svc := service.NewFavoriteService(favRepo, settingsRepo, creds, nil).
		WithFavoriteAIRepo(aiRepo).
		WithAIService(ai)
	return svc, aiRepo, favRepo
}

func seedFavorite(t *testing.T, ctx context.Context, favRepo repository.FavoriteRepository, content string) model.Favorite {
	t.Helper()
	require.NoError(t, favRepo.UpsertMany(ctx, []model.Favorite{{
		Source:       "xfavorites.x",
		SourceItemID: "item-1",
		Title:        "原文标题",
		Summary:      "原文摘要",
		Content:      content,
		SavedAt:      time.Now().UTC(),
	}}))
	list, _, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "xfavorites.x"})
	require.NoError(t, err)
	require.Len(t, list, 1)
	return list[0]
}

func TestFavoriteAITranslate_CacheHitDoesNotCallAI(t *testing.T) {
	ctx := context.Background()
	ai := &fakeFavoriteAI{
		language:  "zh-CN",
		modelName: "test-model",
		complete: func(_ context.Context, _, _ string) (string, error) {
			return `{"title":"译文标题","summary":"译文摘要","content":"译文正文"}`, nil
		},
	}
	svc, _, favRepo := newFavoriteAIService(t, ai)
	fav := seedFavorite(t, ctx, favRepo, "<p>正文内容</p>")

	first, err := svc.TranslateFavorite(ctx, fav.ID, false)
	require.NoError(t, err)
	require.Equal(t, "译文标题", first.TranslatedTitle)

	second, err := svc.TranslateFavorite(ctx, fav.ID, false)
	require.NoError(t, err)
	require.Equal(t, "译文标题", second.TranslatedTitle)
	require.Equal(t, 1, ai.calls, "命中缓存不应重复调用模型")
}

func TestFavoriteAITranslate_ForceRecomputes(t *testing.T) {
	ctx := context.Background()
	ai := &fakeFavoriteAI{
		language:  "zh-CN",
		modelName: "test-model",
		complete: func(_ context.Context, _, _ string) (string, error) {
			return `{"title":"译文标题","summary":"译文摘要","content":"译文正文"}`, nil
		},
	}
	svc, _, favRepo := newFavoriteAIService(t, ai)
	fav := seedFavorite(t, ctx, favRepo, "<p>正文内容</p>")

	_, err := svc.TranslateFavorite(ctx, fav.ID, false)
	require.NoError(t, err)
	_, err = svc.TranslateFavorite(ctx, fav.ID, true)
	require.NoError(t, err)
	require.Equal(t, 2, ai.calls, "force 应忽略缓存重新生成")
}

func TestFavoriteAITranslate_SourceHashInvalidates(t *testing.T) {
	ctx := context.Background()
	ai := &fakeFavoriteAI{
		language:  "zh-CN",
		modelName: "test-model",
		complete: func(_ context.Context, _, _ string) (string, error) {
			return `{"title":"译文标题","summary":"译文摘要","content":"译文正文"}`, nil
		},
	}
	svc, _, favRepo := newFavoriteAIService(t, ai)
	fav := seedFavorite(t, ctx, favRepo, "<p>旧正文</p>")

	_, err := svc.TranslateFavorite(ctx, fav.ID, false)
	require.NoError(t, err)

	// 原文正文变化 → 输入哈希不一致，缓存失效。
	require.NoError(t, favRepo.UpsertMany(ctx, []model.Favorite{{
		Source:       "xfavorites.x",
		SourceItemID: "item-1",
		Title:        "原文标题",
		Summary:      "原文摘要",
		Content:      "<p>新正文内容，已经变了</p>",
		SavedAt:      fav.SavedAt,
	}}))
	_, err = svc.TranslateFavorite(ctx, fav.ID, false)
	require.NoError(t, err)
	require.Equal(t, 2, ai.calls, "原文变化后应按新哈希重新翻译")
}

func TestFavoriteAISummary_PrefersTranslation(t *testing.T) {
	ctx := context.Background()
	ai := &fakeFavoriteAI{
		language:  "zh-CN",
		modelName: "test-model",
		complete: func(_ context.Context, systemPrompt, _ string) (string, error) {
			if strings.Contains(systemPrompt, "翻译") {
				return `{"title":"译文标题","summary":"译文摘要","content":"译文正文"}`, nil
			}
			return `{"summary":"一段总结"}`, nil
		},
	}
	svc, _, favRepo := newFavoriteAIService(t, ai)
	fav := seedFavorite(t, ctx, favRepo, "<p>正文内容</p>")

	_, err := svc.TranslateFavorite(ctx, fav.ID, false)
	require.NoError(t, err)

	// 摘要应以已缓存译文为输入：第二次 Complete 的载荷应包含译文标题。
	_, err = svc.SummarizeFavorite(ctx, fav.ID, false)
	require.NoError(t, err)
	require.Equal(t, 2, ai.calls)
	require.Contains(t, ai.lastInput, "译文标题")
}

func TestFavoriteAINotConfiguredReturnsReadableError(t *testing.T) {
	ctx := context.Background()
	ai := &fakeFavoriteAI{modelName: "", complete: func(_ context.Context, _, _ string) (string, error) {
		return "", nil
	}}
	svc, _, favRepo := newFavoriteAIService(t, ai)
	fav := seedFavorite(t, ctx, favRepo, "<p>正文</p>")

	_, err := svc.TranslateFavorite(ctx, fav.ID, false)
	require.ErrorIs(t, err, service.ErrFavoriteAINotConfigured)

	_, err = svc.SummarizeFavorite(ctx, fav.ID, false)
	require.ErrorIs(t, err, service.ErrFavoriteAINotConfigured)
}

func TestFavoriteAIUpstreamError(t *testing.T) {
	ctx := context.Background()
	ai := &fakeFavoriteAI{
		language:  "zh-CN",
		modelName: "test-model",
		complete: func(_ context.Context, _, _ string) (string, error) {
			return "", errors.New("upstream 500")
		},
	}
	svc, _, favRepo := newFavoriteAIService(t, ai)
	fav := seedFavorite(t, ctx, favRepo, "<p>正文</p>")

	_, err := svc.TranslateFavorite(ctx, fav.ID, false)
	require.ErrorIs(t, err, service.ErrFavoriteAIUpstream)
}

func TestFavoriteAIRepository_CleanupOnDelete(t *testing.T) {
	ctx := context.Background()
	db := testutil.NewTestDB(t)
	favRepo := repository.NewFavoriteRepository(db)
	aiRepo := repository.NewFavoriteAIRepository(db)
	fav := seedFavorite(t, ctx, favRepo, "<p>正文</p>")

	require.NoError(t, aiRepo.SaveTranslation(ctx, fav.ID, "zh-CN", "hash-1", "题", "摘", "正文"))
	require.NoError(t, aiRepo.SaveSummary(ctx, fav.ID, "zh-CN", "hash-1", "总结"))

	require.NoError(t, favRepo.Delete(ctx, fav.ID))

	tr, err := aiRepo.GetTranslation(ctx, fav.ID, "zh-CN")
	require.NoError(t, err)
	require.Nil(t, tr)
	sm, err := aiRepo.GetSummary(ctx, fav.ID, "zh-CN")
	require.NoError(t, err)
	require.Nil(t, sm)
}
