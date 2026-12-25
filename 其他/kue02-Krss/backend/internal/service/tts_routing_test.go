package service_test

import (
	"context"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
)

func TestDefaultTTSModel(t *testing.T) {
	cases := []struct {
		name    string
		baseURL string
		want    string
	}{
		{"官方端点用 Realtime 模型", "https://api.openai.com/v1", service.RealtimeDefaultModel},
		{"官方端点无路径", "https://api.openai.com", service.RealtimeDefaultModel},
		{"官方端点 host 大小写不敏感", "https://API.OPENAI.COM/v1", service.RealtimeDefaultModel},
		{"兼容服务用 tts-1", "https://api.example.com/v1", "tts-1"},
		{"空地址回落 tts-1", "", "tts-1"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			require.Equal(t, tc.want, service.DefaultTTSModel(tc.baseURL))
		})
	}
}

func TestRouteTTS(t *testing.T) {
	cases := []struct {
		name      string
		baseURL   string
		model     string
		wantReal  bool
		wantModel string
	}{
		{"显式 gpt-realtime 模型走 Realtime", "https://api.example.com/v1", "gpt-realtime-2.1-mini", true, "gpt-realtime-2.1-mini"},
		{"显式 Realtime 模型大小写不敏感", "https://api.example.com/v1", "GPT-REALTIME-2.1-mini", true, "GPT-REALTIME-2.1-mini"},
		{"官方端点 tts-1 改写 Realtime", "https://api.openai.com/v1", "tts-1", true, service.RealtimeDefaultModel},
		{"官方端点 tts-1-hd 改写 Realtime", "https://api.openai.com/v1", "tts-1-hd", true, service.RealtimeDefaultModel},
		{"官方端点 gpt-4o-mini-tts 改写 Realtime", "https://api.openai.com/v1", "gpt-4o-mini-tts", true, service.RealtimeDefaultModel},
		{"官方端点快照模型改写 Realtime", "https://api.openai.com/v1", "gpt-4o-mini-tts-2025-03-20", true, service.RealtimeDefaultModel},
		{"官方端点未知模型保持 speech", "https://api.openai.com/v1", "tts-1-hd-custom", false, "tts-1-hd-custom"},
		{"兼容服务 tts-1 保持 speech", "https://api.example.com/v1", "tts-1", false, "tts-1"},
		{"兼容服务 tts-1-hd 保持 speech", "https://api.example.com/v1", "tts-1-hd", false, "tts-1-hd"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			gotReal, gotModel := service.RouteTTS(tc.baseURL, tc.model)
			require.Equal(t, tc.wantReal, gotReal)
			require.Equal(t, tc.wantModel, gotModel)
		})
	}
}

func TestGetTTSConfig_DefaultModelByHost(t *testing.T) {
	svc, repo := newTTSService(t)
	ctx := context.Background()
	require.NoError(t, repo.Set(ctx, "ai.provider", "openai"))
	require.NoError(t, repo.Set(ctx, "ai.api_key", "sk-tts"))
	require.NoError(t, repo.Set(ctx, "ai.base_url", "https://api.openai.com/v1"))
	require.NoError(t, repo.Set(ctx, "ai.model", "gpt-4o-mini"))

	cfg, err := svc.GetTTSConfig(ctx, "")
	require.NoError(t, err)
	require.Equal(t, service.RealtimeDefaultModel, cfg.Model, "官方端点缺省模型应为 Realtime")
}

func TestGetTTSConfig_ExplicitModelOverridesDefault(t *testing.T) {
	svc, repo := newTTSService(t)
	ctx := context.Background()
	require.NoError(t, repo.Set(ctx, "ai.provider", "openai"))
	require.NoError(t, repo.Set(ctx, "ai.api_key", "sk-tts"))
	require.NoError(t, repo.Set(ctx, "ai.base_url", "https://api.openai.com/v1"))
	require.NoError(t, repo.Set(ctx, "ai.model", "gpt-4o-mini"))
	require.NoError(t, repo.Set(ctx, "ai.tts_model", "my-custom-model"))

	cfg, err := svc.GetTTSConfig(ctx, "")
	require.NoError(t, err)
	require.Equal(t, "my-custom-model", cfg.Model, "显式 ai.tts_model 优先于 host 缺省")
}

func TestGetTTSConfig_SelectedProviderDefaultModelByOwnHost(t *testing.T) {
	svc, repo := newTTSService(t)
	seedTTSProvider(t, repo)
	ctx := context.Background()
	providers := `[{"id":"realtime-upstream","name":"Realtime","provider":"compatible","baseUrl":"https://api.openai.com/v1","model":"gpt-realtime-2.1-mini","apiKey":"sk-tts-only"}]`
	require.NoError(t, repo.Set(ctx, "ai.providers", providers))

	cfg, err := svc.GetTTSConfig(ctx, "realtime-upstream")
	require.NoError(t, err)
	require.Equal(t, "https://api.openai.com/v1", cfg.BaseURL)
	require.Equal(t, service.RealtimeDefaultModel, cfg.Model, "指定提供商按自身 baseURL 取缺省模型")
}

func TestIsRealtimeVoice(t *testing.T) {
	cases := []struct {
		voice string
		want  bool
	}{
		{"alloy", true},
		{"Ash", true},
		{"shimmer", true},
		{"cedar", true},
		{"nova", false},
		{"onyx", false},
		{"fable", false},
		{"foo", false},
		{"", false},
	}
	for _, tc := range cases {
		require.Equal(t, tc.want, service.IsRealtimeVoice(tc.voice), "voice=%q", tc.voice)
	}
}
