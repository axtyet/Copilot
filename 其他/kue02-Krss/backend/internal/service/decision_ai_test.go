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
	repo.data["ai.scene_recommend_judge"] = "provider:p1"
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
	repo.data["ai.scene_recommend_judge"] = "provider:p1"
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

// 解耦：质量打分场景配了 TypeSafe 不再触发阅读判定；只有「推荐 · 阅读判定」场景才判定。
func TestJudgeReadingDecision_QualitySceneDoesNotTriggerJudge(t *testing.T) {
	var hits int
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits++
		w.WriteHeader(http.StatusInternalServerError)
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

	score, err := svc.JudgeReadingDecision(context.Background(), "标题", "正文", "想看：\n- 编程")
	require.NoError(t, err)
	require.Nil(t, score)
	require.Zero(t, hits, "质量打分场景不应被阅读判定借用")
	require.False(t, svc.ReadingDecisionSceneReady(context.Background()))
}

// 场景为空 = 不判定：即使扁平「当前使用」是 TypeSafe 的历史库也不跟随。
func TestJudgeReadingDecision_EmptySceneNeverJudges(t *testing.T) {
	var hits int
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits++
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer srv.Close()
	repo := newSettingsRepoStub()
	repo.data["ai.provider"] = "typesafe"
	repo.data["ai.api_key"] = "k"
	repo.data["ai.base_url"] = srv.URL
	repo.data["ai.model"] = "jev-latest"
	svc := service.NewAIService(
		&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{},
		repo, ai.NewRateLimiter(100),
	)

	score, err := svc.JudgeReadingDecision(context.Background(), "标题", "正文", "想看：\n- 编程")
	require.NoError(t, err)
	require.Nil(t, score)
	require.Zero(t, hits)
	require.False(t, svc.ReadingDecisionSceneReady(context.Background()))
}

// 「推荐 · 阅读判定」场景配置了 TypeSafe 才报告就绪。
func TestReadingDecisionSceneReady_RequiresRecommendJudgeScene(t *testing.T) {
	providers, err := json.Marshal([]service.AIProviderConfig{
		{ID: "p1", Name: "TS", Provider: "typesafe", BaseURL: "https://api.typesafe.ai", Model: "jev-latest", APIKey: "k"},
		{ID: "p2", Name: "Chat", Provider: "openai", BaseURL: "https://api.openai.com", Model: "gpt-4o-mini", APIKey: "k"},
	})
	require.NoError(t, err)
	repo := newSettingsRepoStub()
	repo.data["ai.providers"] = string(providers)
	svc := service.NewAIService(
		&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{},
		repo, ai.NewRateLimiter(100),
	)

	require.False(t, svc.ReadingDecisionSceneReady(context.Background()), "未配置场景不就绪")
	repo.data["ai.scene_recommend_judge"] = "provider:p2"
	require.False(t, svc.ReadingDecisionSceneReady(context.Background()), "普通聊天提供商不就绪")
	repo.data["ai.scene_recommend_judge"] = "provider:p1"
	require.True(t, svc.ReadingDecisionSceneReady(context.Background()))
}

// 阅读判定场景指向已删除的提供商 / 没配模型的 TypeSafe 提供商：都不就绪，且删卡不会回落到
// 扁平的「当前使用」配置（即使它恰好是 TypeSafe 也不判定）。
func TestReadingDecisionSceneReady_DeletedProviderAndMissingModel(t *testing.T) {
	providers, err := json.Marshal([]service.AIProviderConfig{
		{ID: "ts", Name: "TS", Provider: "typesafe", BaseURL: "https://api.typesafe.ai", Model: "jev-latest", APIKey: "k"},
		{ID: "ts-empty", Name: "TS Empty", Provider: "typesafe", BaseURL: "https://api.typesafe.ai", Model: "", APIKey: "k"},
	})
	require.NoError(t, err)
	repo := newSettingsRepoStub()
	repo.data["ai.providers"] = string(providers)
	// 扁平配置是 TypeSafe 的极端旧库，验证删卡时不回落到它。
	repo.data["ai.provider"] = "typesafe"
	repo.data["ai.base_url"] = "http://127.0.0.1:1"
	repo.data["ai.model"] = "jev-latest"
	repo.data["ai.api_key"] = "k"
	svc := service.NewAIService(
		&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{},
		repo, ai.NewRateLimiter(100),
	)

	repo.data["ai.scene_recommend_judge"] = "provider:gone"
	require.False(t, svc.ReadingDecisionSceneReady(context.Background()), "删卡场景不应回落扁平配置")
	score, err := svc.JudgeReadingDecision(context.Background(), "标题", "正文", "想看：\n- 编程")
	require.NoError(t, err)
	require.Nil(t, score, "删卡场景不判定")

	repo.data["ai.scene_recommend_judge"] = "provider:ts-empty"
	require.False(t, svc.ReadingDecisionSceneReady(context.Background()), "所选提供商没配模型不就绪")

	repo.data["ai.scene_recommend_judge"] = "provider:ts#jev-custom"
	require.True(t, svc.ReadingDecisionSceneReady(context.Background()), "指定模型的 TypeSafe 场景就绪")
}

// 画像归纳走「推荐 · 画像生成」场景：覆盖配置的模型生效，且不借用自动化场景。
func TestCompleteRecommendProfile_UsesRecommendProfileScene(t *testing.T) {
	var models []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v1/chat/completions" {
			http.NotFound(w, r)
			return
		}
		var body map[string]any
		_ = json.NewDecoder(r.Body).Decode(&body)
		model, _ := body["model"].(string)
		models = append(models, model)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"id":"x","object":"chat.completion","created":0,"model":"profile-model","choices":[{"index":0,"message":{"role":"assistant","content":"想看：\n- 编程"},"finish_reason":"stop"}]}`))
	}))
	defer srv.Close()
	providers, err := json.Marshal([]service.AIProviderConfig{
		{ID: "chat", Name: "Chat", Provider: "compatible", BaseURL: srv.URL + "/v1", Model: "profile-model", APIKey: "k"},
		{ID: "auto", Name: "Auto", Provider: "compatible", BaseURL: srv.URL + "/v1", Model: "auto-model", APIKey: "k"},
	})
	require.NoError(t, err)
	repo := newSettingsRepoStub()
	repo.data["ai.provider"] = "openai"
	repo.data["ai.api_key"] = "main-key"
	repo.data["ai.model"] = "main-model"
	repo.data["ai.providers"] = string(providers)
	repo.data["ai.scene_automation"] = "provider:auto"
	repo.data["ai.scene_recommend_profile"] = "provider:chat"
	svc := service.NewAIService(
		&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{},
		repo, ai.NewRateLimiter(100),
	)

	out, err := svc.CompleteRecommendProfile(context.Background(), "sys", "content")
	require.NoError(t, err)
	require.Equal(t, "想看：\n- 编程", out)
	require.Equal(t, []string{"profile-model"}, models, "用画像场景指定的提供商/模型，不借用自动化场景")
}
