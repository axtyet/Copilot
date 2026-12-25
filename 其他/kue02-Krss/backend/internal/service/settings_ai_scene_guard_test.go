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
