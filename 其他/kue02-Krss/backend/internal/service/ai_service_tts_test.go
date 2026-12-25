package service_test

import (
	"context"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

func newTTSService(t *testing.T) (service.AIService, repository.SettingsRepository) {
	t.Helper()
	db := testutil.NewTestDB(t)
	settingsRepo := repository.NewSettingsRepository(db)
	svc := service.NewAIService(nil, nil, nil, settingsRepo, nil)
	return svc, settingsRepo
}

func seedTTSProvider(t *testing.T, repo repository.SettingsRepository) {
	t.Helper()
	ctx := context.Background()
	require.NoError(t, repo.Set(ctx, "ai.provider", "openai"))
	require.NoError(t, repo.Set(ctx, "ai.api_key", "sk-tts"))
	require.NoError(t, repo.Set(ctx, "ai.base_url", "https://api.example.com/v1"))
	require.NoError(t, repo.Set(ctx, "ai.model", "gpt-4o-mini"))
}

func TestGetTTSConfig_Defaults(t *testing.T) {
	svc, repo := newTTSService(t)
	seedTTSProvider(t, repo)

	cfg, err := svc.GetTTSConfig(context.Background(), "")
	require.NoError(t, err)
	require.Equal(t, "https://api.example.com/v1", cfg.BaseURL)
	require.Equal(t, "sk-tts", cfg.APIKey)
	require.Equal(t, "tts-1", cfg.Model, "default TTS model")
	require.Equal(t, "alloy", cfg.Voice, "default TTS voice")
}

func TestGetTTSConfig_Overrides(t *testing.T) {
	svc, repo := newTTSService(t)
	seedTTSProvider(t, repo)
	ctx := context.Background()
	require.NoError(t, repo.Set(ctx, "ai.tts_model", "tts-1-hd"))
	require.NoError(t, repo.Set(ctx, "ai.tts_voice", "nova"))

	cfg, err := svc.GetTTSConfig(ctx, "")
	require.NoError(t, err)
	require.Equal(t, "tts-1-hd", cfg.Model)
	require.Equal(t, "nova", cfg.Voice)
}

func TestGetTTSConfig_MissingProvider(t *testing.T) {
	svc, _ := newTTSService(t)

	_, err := svc.GetTTSConfig(context.Background(), "")
	require.Error(t, err)
}

func TestGetTTSConfig_SelectedProvider(t *testing.T) {
	svc, repo := newTTSService(t)
	seedTTSProvider(t, repo)
	ctx := context.Background()
	providers := `[{"id":"tts-only","name":"TTS Only","provider":"compatible","baseUrl":"https://tts.example.com/v1","model":"tts-1","apiKey":"sk-tts-only"}]`
	require.NoError(t, repo.Set(ctx, "ai.providers", providers))
	require.NoError(t, repo.Set(ctx, "ai.tts_voice", "shimmer"))

	cfg, err := svc.GetTTSConfig(ctx, "tts-only")
	require.NoError(t, err)
	require.Equal(t, "https://tts.example.com/v1", cfg.BaseURL)
	require.Equal(t, "sk-tts-only", cfg.APIKey)
	require.Equal(t, "tts-1", cfg.Model)
	require.Equal(t, "shimmer", cfg.Voice)
}

func TestGetTTSConfig_SelectedProviderNotFound(t *testing.T) {
	svc, repo := newTTSService(t)
	seedTTSProvider(t, repo)
	_, err := svc.GetTTSConfig(context.Background(), "nope")
	require.Error(t, err)
}
