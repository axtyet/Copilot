package service_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strconv"
	"sync/atomic"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/service"
	"krss/backend/internal/service/ai"

	"github.com/stretchr/testify/require"
)

// TypeSafe（Jev）意图判定阈值：noul 0.59 不命中、0.6 命中（边界锁定）。
func TestJudgeIntent_TypeSafeThreshold(t *testing.T) {
	for _, tc := range []struct {
		noul    float64
		matched bool
	}{
		{0.59, false},
		{0.60, true},
	} {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"answers":{"match":{"type":"noul","noul":` +
				strconv.FormatFloat(tc.noul, 'f', -1, 64) + `,"confidence":0.8}}}`))
		}))
		providers, err := json.Marshal([]service.AIProviderConfig{{
			ID: "p1", Name: "TS", Provider: "typesafe", BaseURL: srv.URL, Model: "jev", APIKey: "k",
		}})
		require.NoError(t, err)
		repo := newSettingsRepoStub()
		repo.data["ai.providers"] = string(providers)
		repo.data["ai.scene_quality"] = "provider:p1"
		svc := service.NewAIService(
			&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{},
			repo, ai.NewRateLimiter(100),
		)

		matched, confidence, err := svc.JudgeIntent(context.Background(), "标题", "正文内容", "关于天气")
		require.NoError(t, err)
		require.Equal(t, tc.matched, matched)
		require.InDelta(t, 0.8, confidence, 1e-9)
		srv.Close()
	}
}

// 回退普通聊天模型（openai 协议 Responses API）：YES / NO 正常解析；解析不出来返回 err（不猜）。
func TestJudgeIntent_ModelFallbackParse(t *testing.T) {
	for _, tc := range []struct {
		answer  string
		matched bool
		wantErr bool
	}{
		{"YES", true, false},
		{"NO", false, false},
		{"也许吧", false, true},
	} {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", "application/json")
			resp := map[string]any{
				"id": "resp_1", "object": "response", "status": "completed",
				"output": []map[string]any{{
					"type": "message", "id": "msg_1", "status": "completed", "role": "assistant",
					"content": []map[string]any{{"type": "output_text", "text": tc.answer, "annotations": []any{}}},
				}},
			}
			_ = json.NewEncoder(w).Encode(resp)
		}))
		repo := newSettingsRepoStub()
		repo.data["ai.provider"] = "openai"
		repo.data["ai.api_key"] = "k"
		repo.data["ai.base_url"] = srv.URL
		repo.data["ai.model"] = "gpt-4o-mini"
		svc := service.NewAIService(
			&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{},
			repo, ai.NewRateLimiter(100),
		)

		matched, _, err := svc.JudgeIntent(context.Background(), "标题", "正文内容", "关于天气")
		if tc.wantErr {
			require.Error(t, err)
			require.False(t, matched)
		} else {
			require.NoError(t, err)
			require.Equal(t, tc.matched, matched)
		}
		srv.Close()
	}
}

// 模型调用失败/超时 → err 返回，规则侧按不命中处理（fail open，不阻塞入库）。
func TestJudgeIntent_ModelFailureReturnsErr(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	}))
	repo := newSettingsRepoStub()
	repo.data["ai.provider"] = "openai"
	repo.data["ai.api_key"] = "k"
	repo.data["ai.base_url"] = srv.URL
	repo.data["ai.model"] = "gpt-4o-mini"
	svc := service.NewAIService(
		&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{},
		repo, ai.NewRateLimiter(100),
	)

	matched, _, err := svc.JudgeIntent(context.Background(), "标题", "正文内容", "关于天气")
	require.Error(t, err)
	require.False(t, matched)
	srv.Close()
}

// 缓存键：同一段文本，intent 与 ai_relevance 必须落到不同键上，不能串。
func TestJudgeIntent_CacheKeysDoNotCollide(t *testing.T) {
	relevanceHash := service.AIJudgementHashForTest(model.FilterFieldAIRelevance, "天气")
	intentHash := service.AIJudgementHashForTest(model.FilterFieldIntent, "天气")
	require.NotEqual(t, relevanceHash, intentHash)

	// 两条不同的意图句，键也不同
	otherIntentHash := service.AIJudgementHashForTest(model.FilterFieldIntent, "体育")
	require.NotEqual(t, intentHash, otherIntentHash)
}

// 正文先去标签再送判；state 带 title / content / intent。
func TestJudgeIntent_TypeSafeStripsHTML(t *testing.T) {
	var got map[string]any
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewDecoder(r.Body).Decode(&got)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"answers":{"match":{"type":"noul","noul":0.9}}}`))
	}))
	defer srv.Close()
	providers, err := json.Marshal([]service.AIProviderConfig{{
		ID: "p1", Name: "TS", Provider: "typesafe", BaseURL: srv.URL, Model: "jev", APIKey: "k",
	}})
	require.NoError(t, err)
	repo := newSettingsRepoStub()
	repo.data["ai.providers"] = string(providers)
	repo.data["ai.scene_quality"] = "provider:p1"
	svc := service.NewAIService(
		&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{},
		repo, ai.NewRateLimiter(100),
	)

	matched, _, err := svc.JudgeIntent(context.Background(), "标题", "<p>正文<b>内容</b></p>", "关于天气")
	require.NoError(t, err)
	require.True(t, matched)
	state, _ := got["state"].(map[string]any)
	content, _ := state["content"].(string)
	require.Contains(t, content, "正文")
	require.Contains(t, content, "内容")
	require.NotContains(t, content, "<p>")
	require.NotContains(t, content, "<b>")
	require.Equal(t, "关于天气", state["intent"])
}

// 回退聊天模型走自动化场景（与 ai_relevance 的 Complete 同源），不是质量场景。
func TestJudgeIntent_ModelFallbackUsesAutomationScene(t *testing.T) {
	var automationHits int32
	autoSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&automationHits, 1)
		w.Header().Set("Content-Type", "application/json")
		resp := map[string]any{
			"id": "resp_1", "object": "response", "status": "completed",
			"output": []map[string]any{{
				"type": "message", "id": "msg_1", "status": "completed", "role": "assistant",
				"content": []map[string]any{{"type": "output_text", "text": "YES", "annotations": []any{}}},
			}},
		}
		_ = json.NewEncoder(w).Encode(resp)
	}))
	defer autoSrv.Close()
	var qualityHits int32
	qualSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&qualityHits, 1)
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer qualSrv.Close()
	providers, err := json.Marshal([]service.AIProviderConfig{
		{ID: "auto", Name: "Auto", Provider: "openai", BaseURL: autoSrv.URL, Model: "gpt-4o-mini", APIKey: "k"},
		{ID: "qual", Name: "Qual", Provider: "openai", BaseURL: qualSrv.URL, Model: "gpt-4o-mini", APIKey: "k"},
	})
	require.NoError(t, err)
	repo := newSettingsRepoStub()
	repo.data["ai.providers"] = string(providers)
	repo.data["ai.scene_quality"] = "provider:qual"
	repo.data["ai.scene_automation"] = "provider:auto"
	svc := service.NewAIService(
		&summaryRepoStub{}, &translationRepoStub{}, &listTranslationRepoStub{},
		repo, ai.NewRateLimiter(100),
	)

	matched, _, err := svc.JudgeIntent(context.Background(), "标题", "正文内容", "关于天气")
	require.NoError(t, err)
	require.True(t, matched)
	require.Equal(t, int32(1), atomic.LoadInt32(&automationHits))
	require.Zero(t, atomic.LoadInt32(&qualityHits), "回退不应使用质量场景配置")
}
