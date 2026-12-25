package service

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

func TestParsePodcastTranslatedSegments(t *testing.T) {
	answer := "```json\n{\"segments\":[{\"id\":0,\"text\":\"你好\"},{\"id\":2,\"text\":\"世界 \\\"啊\\\"\"}]}\n```"
	got := parsePodcastTranslatedSegments(answer, []int{0, 1, 2})
	require.Equal(t, "你好", got[0])
	require.Empty(t, got[1])
	require.Equal(t, "世界 \"啊\"", got[2])

	// 模型输出带解释文字时，兜底正则仍能捞出成对的 id/text。
	salvaged := parsePodcastTranslatedSegments(`好的：{"segments":[{"id":1,"text":"第二句"}]} 以上。`, []int{1})
	require.Equal(t, "第二句", salvaged[1])
}

func TestSubtitleAlreadyInTargetLanguage(t *testing.T) {
	require.True(t, subtitleAlreadyInTargetLanguage("这是中文句子", "zh-CN"))
	require.False(t, subtitleAlreadyInTargetLanguage("This is English.", "zh-CN"))
	require.True(t, subtitleAlreadyInTargetLanguage("This is English.", "en"))
}

func TestTranslatePodcastSubtitles_PolishedUsesContextAndPolishPass(t *testing.T) {
	calls := 0
	var systems []string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		require.Equal(t, "/v1/responses", r.URL.Path)
		var req struct {
			Instructions string `json:"instructions"`
		}
		require.NoError(t, json.NewDecoder(r.Body).Decode(&req))
		system := req.Instructions
		systems = append(systems, system)
		calls++
		var content string
		switch {
		case strings.Contains(system, "语境准备助手"):
			content = `{"summary":"聊开源","speakers":[{"original":"Alice","translated":"爱丽丝"}],"glossary":[{"source":"RSS","target":"RSS"}]}`
		case strings.Contains(system, "润色审校"):
			content = `{"segments":[{"id":0,"text":"你好（润色）"},{"id":1,"text":"世界（润色）"}]}`
		default:
			content = `{"segments":[{"id":0,"text":"你好"},{"id":1,"text":"世界"}]}`
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"id": "resp-1", "created_at": 1, "model": "fake-model", "object": "response",
			"status": "completed", "instructions": req.Instructions,
			"output": []map[string]any{{
				"id": "item-1", "type": "message", "role": "assistant", "status": "completed",
				"content": []map[string]any{{"type": "output_text", "text": content, "annotations": []any{}}},
			}},
		})
	}))
	defer server.Close()

	db := testutil.NewTestDB(t)
	settingsRepo := repository.NewSettingsRepository(db)
	ctx := context.Background()
	require.NoError(t, settingsRepo.Set(ctx, "ai.translate_channels", "[]"))
	require.NoError(t, settingsRepo.Set(ctx, "ai.provider", "openai"))
	require.NoError(t, settingsRepo.Set(ctx, "ai.base_url", server.URL+"/v1"))
	require.NoError(t, settingsRepo.Set(ctx, "ai.api_key", "test-key"))
	require.NoError(t, settingsRepo.Set(ctx, "ai.model", "fake-model"))
	aiSvc := NewAIServiceWithFeedContext(nil, nil, nil, settingsRepo, nil, nil, nil).(*aiService)

	fastReady, aiReady, model := aiSvc.PodcastTranslationCapabilities(ctx)
	require.False(t, fastReady)
	require.True(t, aiReady)
	require.Equal(t, "fake-model", model)

	var steps []string
	result, err := aiSvc.TranslatePodcastSubtitles(ctx, PodcastSubtitleTranslationRequest{
		EntryID: 1, Title: "EP1", Show: "Show", Description: "desc", TargetLang: "zh-CN", Mode: PodcastTranslationModePolished,
		Segments: []string{"Hello", "World"},
	}, func(progress PodcastSubtitleTranslationProgress) { steps = append(steps, progress.Step) })
	require.NoError(t, err)
	require.Equal(t, []string{"你好（润色）", "世界（润色）"}, result.Segments)
	require.Equal(t, "fake-model", result.Model)
	require.Equal(t, 3, calls)
	require.Contains(t, systems[0], "语境准备助手")
	require.Contains(t, systems[2], "润色审校")
	require.Contains(t, steps, "prepare_context")
	require.Contains(t, steps, "polish")
}
