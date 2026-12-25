package service_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"krss/backend/internal/service"
	"krss/backend/internal/service/ai"

	"github.com/stretchr/testify/require"
)

// 阅读判定请求：state 带 title / HTML 清洗后的正文（≤4000 rune）/ 自动画像 learned；
// 两个问题 want（score 4 档）与 skip（noul）；结果按概率加权归一。
func TestJudgeReadingDecision_RequestAndScore(t *testing.T) {
	var got map[string]any
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewDecoder(r.Body).Decode(&got)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"answers":{` +
			`"want":{"type":"score","score":3,"confidence":0.85,"legend":{"0":"不想看","1":"可有可无","2":"想读","3":"必读"},"probabilities":{"2":0.4,"3":0.6}},` +
			`"skip":{"type":"noul","noul":0.05,"confidence":0.8}}}`))
	}))
	defer srv.Close()
	providers, err := json.Marshal([]service.AIProviderConfig{{
		ID: "p1", Name: "TS", Provider: "typesafe", BaseURL: srv.URL, Model: "jev-latest", APIKey: "k",
	}})
	require.NoError(t, err)
	repo := newSettingsRepoStub()
	repo.data["ai.providers"] = string(providers)
	repo.data["ai.scene_quality"] = "provider:p1"
	svc := service.NewAIService(
		&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{},
		repo, ai.NewRateLimiter(100),
	)

	longHTML := "<p>" + strings.Repeat("长", 5000) + "</p><script>bad()</script>"
	learned := "想看：\n- 编程\n不想看：\n- 广告"
	score, err := svc.JudgeReadingDecision(context.Background(), "标题", longHTML, learned)
	require.NoError(t, err)
	require.NotNil(t, score)
	require.InDelta(t, (0.4*2.0+0.6*3.0)/3.0, score.Want, 1e-9)
	require.InDelta(t, 0.05, score.SkipProb, 1e-9)
	require.InDelta(t, 0.85, score.Confidence, 1e-9)
	require.Equal(t, "jev-latest", score.Model)

	state, _ := got["state"].(map[string]any)
	require.Equal(t, "标题", state["title"])
	require.Equal(t, learned, state["learned"])
	content, _ := state["content"].(string)
	require.NotContains(t, content, "<p>")
	require.LessOrEqual(t, len([]rune(content)), 4000)
	require.Greater(t, len([]rune(content)), 0)

	questions, _ := got["questions"].(map[string]any)
	wantQ, _ := questions["want"].(map[string]any)
	require.Equal(t, "score", wantQ["type"])
	skipQ, _ := questions["skip"].(map[string]any)
	require.Equal(t, "noul", skipQ["type"])
}

// 自动画像为空 / 场景非 TypeSafe（非质量场景聊天模型）→ fail open 返回 (nil, nil)，不发请求。
func TestJudgeReadingDecision_FailOpenNoRequest(t *testing.T) {
	var hits int
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits++
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer srv.Close()
	providers, err := json.Marshal([]service.AIProviderConfig{{
		ID: "p1", Name: "Chat", Provider: "openai", BaseURL: srv.URL, Model: "gpt-4o-mini", APIKey: "k",
	}})
	require.NoError(t, err)
	repo := newSettingsRepoStub()
	repo.data["ai.providers"] = string(providers)
	repo.data["ai.scene_quality"] = "provider:p1"
	svc := service.NewAIService(
		&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{},
		repo, ai.NewRateLimiter(100),
	)

	score, err := svc.JudgeReadingDecision(context.Background(), "标题", "正文", "  ")
	require.NoError(t, err)
	require.Nil(t, score)

	score, err = svc.JudgeReadingDecision(context.Background(), "标题", "正文", "想看：\n- 编程\n不想看：\n- 广告")
	require.NoError(t, err)
	require.Nil(t, score, "非 TypeSafe 场景不判定")
	require.Zero(t, hits)
}
