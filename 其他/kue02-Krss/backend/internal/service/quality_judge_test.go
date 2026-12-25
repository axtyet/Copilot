package service_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"krss/backend/internal/service"
	"krss/backend/internal/service/ai"

	"github.com/stretchr/testify/require"
)

// TestAIService_JudgeQuality_TypeSafeScene 走真实 JudgeQuality 路径（场景 quality → typesafe 提供商），
// 用官方文档形状的 Score 响应（legend 是 object）。issue #12 rubric 改造后：
// 请求体里每个维度 + 整体 quality 都是 score 问题且 criteria 为有序数组；
// 整体分 3.4/5 → 68；各维全满、无推广 → weighted 100（value 4 / orig 4 / read 4 / rel 4 / promo 0 反向）
// → final = round((100+68)/2) = 84；confidence=0.8。
func TestAIService_JudgeQuality_TypeSafeScene(t *testing.T) {
	var gotQuestions map[string]struct {
		Type     string      `json:"type"`
		Criteria interface{} `json:"criteria"`
	}
	var gotCriteria []interface{}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			Questions map[string]struct {
				Type     string      `json:"type"`
				Criteria interface{} `json:"criteria"`
			} `json:"questions"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		gotQuestions = body.Questions
		if c, ok := body.Questions["quality"].Criteria.([]interface{}); ok {
			gotCriteria = c
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"answers":{
			"quality":{"type":"score","score":3.4,"confidence":0.8,
				"legend":{"0":"a","1":"b","2":"c","3":"d","4":"e","5":"f"},
				"probabilities":{"0":0.0,"1":0.0,"2":0.1,"3":0.5,"4":0.4,"5":0.0}},
			"value":{"type":"score","score":4.0},
			"originality":{"type":"score","score":4.0},
			"readability":{"type":"score","score":4.0},
			"relevance":{"type":"score","score":4.0},
			"promotion":{"type":"score","score":0.0},
			"category":{"type":"choice","choice":"教程"},
			"is_ad":{"type":"noul","noul":0.05},
			"is_clickbait":{"type":"noul","noul":0.1}
		}}`))
	}))
	defer srv.Close()

	providers, err := json.Marshal([]service.AIProviderConfig{{
		ID:       "p1",
		Name:     "TS",
		Provider: "typesafe",
		BaseURL:  srv.URL,
		Model:    "jev-latest",
		APIKey:   "k",
	}})
	require.NoError(t, err)

	repo := newSettingsRepoStub()
	repo.data["ai.provider"] = "openai"
	repo.data["ai.api_key"] = "flat-key"
	repo.data["ai.model"] = "gpt-4o-mini"
	repo.data["ai.providers"] = string(providers)
	repo.data["ai.scene_quality"] = "provider:p1"

	svc := service.NewAIService(
		&summaryRepoStub{},
		&translationRepoStub{},
		&listTranslationRepoStub{},
		repo,
		ai.NewRateLimiter(100),
	)

	score, err := svc.JudgeQuality(context.Background(), "标题", "正文内容")
	require.NoError(t, err)
	require.NotNil(t, score)
	require.Equal(t, 68, score.Details["overall"])
	require.Equal(t, 100, score.Details["weighted"])
	require.Equal(t, 84, score.Quality)
	require.InDelta(t, 0.8, score.Confidence, 1e-9)
	require.Equal(t, "教程", score.Category)
	require.False(t, score.IsAd)
	require.Equal(t, "TS", score.ProviderName)

	// 请求体里 quality 的 criteria 必须是有序数组（6 档），而不是 map。
	require.NotNil(t, gotQuestions)
	require.Equal(t, "score", gotQuestions["quality"].Type)
	require.Len(t, gotCriteria, 6)
}

// TestAIService_JudgeQuality_TypeSafeScene_NoFlatKey P2-A 回归：
// 扁平 ai.api_key / ai.model 为空，但 scene_quality=provider:<id> 指向已保存的 typesafe 提供商时，
// JudgeQuality 仍应成功走该提供商（不能报 "AI API key/model is not configured"）。
func TestAIService_JudgeQuality_TypeSafeScene_NoFlatKey(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"answers":{
			"quality":{"type":"score","score":3.0,"confidence":0.7,
				"legend":{"0":"a","1":"b","2":"c","3":"d","4":"e","5":"f"},
				"probabilities":{"0":0.0,"1":0.0,"2":0.2,"3":0.6,"4":0.2,"5":0.0}},
			"value":{"type":"score","score":3.0},
			"originality":{"type":"score","score":3.0},
			"readability":{"type":"score","score":3.0},
			"relevance":{"type":"score","score":3.0},
			"promotion":{"type":"score","score":3.0},
			"category":{"type":"choice","choice":"新闻资讯"},
			"is_ad":{"type":"noul","noul":0.1},
			"is_clickbait":{"type":"noul","noul":0.2}
		}}`))
	}))
	defer srv.Close()

	providers, err := json.Marshal([]service.AIProviderConfig{{
		ID:       "ts",
		Name:     "TS",
		Provider: "typesafe",
		BaseURL:  srv.URL,
		Model:    "jev-latest",
		APIKey:   "ts-key",
	}})
	require.NoError(t, err)

	repo := newSettingsRepoStub()
	// 关键：扁平 key/model 为空，只有场景覆盖指向 typesafe。
	repo.data["ai.providers"] = string(providers)
	repo.data["ai.scene_quality"] = "provider:ts"

	svc := service.NewAIService(
		&summaryRepoStub{},
		&translationRepoStub{},
		&listTranslationRepoStub{},
		repo,
		ai.NewRateLimiter(100),
	)

	score, err := svc.JudgeQuality(context.Background(), "标题", "正文")
	require.NoError(t, err)
	require.NotNil(t, score)
	// 整体 3/5 → 60；前四维 3/4、推广 3/4 反向 0.25 → weighted = (0.35+0.2+0.15+0.15)*0.75 + 0.15*0.25 = 0.675 → 68
	// final = round((68+60)/2) = 64
	require.Equal(t, 60, score.Details["overall"])
	require.Equal(t, 68, score.Details["weighted"])
	require.Equal(t, 64, score.Quality)
	require.InDelta(t, 0.7, score.Confidence, 1e-9)
	require.Equal(t, "TS", score.ProviderName)
}
