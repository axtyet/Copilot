package service_test

import (
	"context"
	"testing"

	"krss/backend/internal/service"
	"krss/backend/internal/service/ai"

	"github.com/stretchr/testify/require"
)

func typesafeProvider(id string) service.AIProviderConfig {
	return service.AIProviderConfig{
		ID:       id,
		Name:     "TS",
		Provider: "typesafe",
		BaseURL:  "https://api.typesafe.ai",
		Model:    "jev-latest",
		APIKey:   "k",
	}
}

func openaiProvider(id string) service.AIProviderConfig {
	return service.AIProviderConfig{
		ID:       id,
		Name:     "OpenAI",
		Provider: "openai",
		BaseURL:  "https://api.openai.com",
		Model:    "gpt-4o-mini",
		APIKey:   "k",
	}
}

// 不允许把 TypeSafe 设为「当前使用」。
func TestSetAISettings_RejectsTypeSafeAsActive(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	err := svc.SetAISettings(context.Background(), &service.AISettings{
		Provider:         "typesafe",
		APIKey:           "k",
		BaseURL:          "https://api.typesafe.ai",
		Model:            "jev-latest",
		Providers:        []service.AIProviderConfig{typesafeProvider("p1")},
		ActiveProviderID: "p1",
	})
	require.ErrorIs(t, err, service.ErrInvalid)
	require.Contains(t, err.Error(), "当前使用")
}

// 翻译/摘要/自动化场景不允许指向 typesafe 提供商。
func TestSetAISettings_RejectsTypeSafeInNonQualityScene(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	err := svc.SetAISettings(context.Background(), &service.AISettings{
		Provider:         "openai",
		APIKey:           "k",
		Model:            "gpt-4o-mini",
		Providers:        []service.AIProviderConfig{typesafeProvider("p1"), openaiProvider("p2")},
		ActiveProviderID: "p2",
		SceneTranslate:   "provider:p1",
	})
	require.ErrorIs(t, err, service.ErrInvalid)
	require.Contains(t, err.Error(), "质量打分")
}

// 质量打分场景允许指向 typesafe 提供商，并原样落库。
func TestSetAISettings_AllowsTypeSafeForQualityScene(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	err := svc.SetAISettings(context.Background(), &service.AISettings{
		Provider:         "openai",
		APIKey:           "k",
		Model:            "gpt-4o-mini",
		Providers:        []service.AIProviderConfig{typesafeProvider("p1"), openaiProvider("p2")},
		ActiveProviderID: "p2",
		SceneQuality:     "provider:p1",
	})
	require.NoError(t, err)
	require.Equal(t, "provider:p1", repo.data["ai.scene_quality"])
}

// 推荐 · 画像生成场景走聊天补全：不允许指向 typesafe；普通提供商原样落库。
func TestSetAISettings_RecommendProfileScene(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	err := svc.SetAISettings(context.Background(), &service.AISettings{
		Provider:              "openai",
		APIKey:                "k",
		Model:                 "gpt-4o-mini",
		Providers:             []service.AIProviderConfig{typesafeProvider("p1"), openaiProvider("p2")},
		ActiveProviderID:      "p2",
		SceneRecommendProfile: "provider:p1",
	})
	require.ErrorIs(t, err, service.ErrInvalid)
	require.Contains(t, err.Error(), "画像生成")

	err = svc.SetAISettings(context.Background(), &service.AISettings{
		Provider:              "openai",
		APIKey:                "k",
		Model:                 "gpt-4o-mini",
		Providers:             []service.AIProviderConfig{typesafeProvider("p1"), openaiProvider("p2")},
		ActiveProviderID:      "p2",
		SceneRecommendProfile: "provider:p2#gpt-4o",
	})
	require.NoError(t, err)
	require.Equal(t, "provider:p2#gpt-4o", repo.data["ai.scene_recommend_profile"])
}

// 推荐 · 阅读判定场景只接受 TypeSafe：普通模型拒绝，typesafe 原样落库，空 = 不判定。
func TestSetAISettings_RecommendJudgeSceneRequiresTypeSafe(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	base := func() *service.AISettings {
		return &service.AISettings{
			Provider:         "openai",
			APIKey:           "k",
			Model:            "gpt-4o-mini",
			Providers:        []service.AIProviderConfig{typesafeProvider("p1"), openaiProvider("p2")},
			ActiveProviderID: "p2",
		}
	}

	req := base()
	req.SceneRecommendJudge = "provider:p2"
	err := svc.SetAISettings(context.Background(), req)
	require.ErrorIs(t, err, service.ErrInvalid)
	require.Contains(t, err.Error(), "TypeSafe")

	req = base()
	req.SceneRecommendJudge = "provider:p1"
	require.NoError(t, svc.SetAISettings(context.Background(), req))
	require.Equal(t, "provider:p1", repo.data["ai.scene_recommend_judge"])

	// 清空 = 不判定，允许保存为空串。
	req = base()
	req.SceneRecommendJudge = ""
	require.NoError(t, svc.SetAISettings(context.Background(), req))
	require.Equal(t, "", repo.data["ai.scene_recommend_judge"])
}
