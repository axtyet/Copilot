package handler_test

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/handler"
	repositorymock "krss/backend/internal/repository/mock"
	"krss/backend/internal/service"
	"krss/backend/internal/service/ai"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"
)

// issue #32 端到端回归（P3-3(e)）：POST /api/ai/summarize 带列表截断正文（前 2000 字符）
// → 服务层回库取全文 → 真正送模型的是全文，响应流与摘要缓存都是基于全文的摘要。
func TestAIHandler_Summarize_TruncatedContentUsesFullEntryContent(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	full := "<p>" + strings.Repeat("leading paragraph about self hosted rss readers. ", 120) + "</p>" +
		"<p>E2E_TAIL_MARKER 这是只有回库取全文才能看到的尾部内容。</p>"
	runes := []rune(full)
	require.Greater(t, len(runes), 2000)
	truncated := string(runes[:2000])
	require.NotContains(t, truncated, "E2E_TAIL_MARKER")

	// 假模型：按收到的请求体里有没有尾部标记返回不同摘要，直接暴露「送的是全文还是截断正文」。
	var mu sync.Mutex
	var bodies []string
	modelServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		_ = r.Body.Close()
		mu.Lock()
		bodies = append(bodies, string(body))
		mu.Unlock()
		summary := "TRUNCATED_SUMMARY"
		if strings.Contains(string(body), "E2E_TAIL_MARKER") {
			summary = "FULL_CONTENT_SUMMARY"
		}
		if strings.Contains(string(body), `"stream":true`) {
			w.Header().Set("Content-Type", "text/event-stream")
			chunk := `{"id":"chatcmpl-1","object":"chat.completion.chunk","created":1,"model":"m1","choices":[{"delta":{"content":"` + summary + `"},"finish_reason":"stop","index":0}]}`
			_, _ = io.WriteString(w, "data: "+chunk+"\n\n")
			_, _ = io.WriteString(w, "data: [DONE]\n\n")
			if flusher, ok := w.(http.Flusher); ok {
				flusher.Flush()
			}
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"choices":[{"message":{"role":"assistant","content":"` + summary + `"}}]}`))
	}))
	t.Cleanup(modelServer.Close)

	settingsData := map[string]string{
		"ai.provider":         "compatible",
		"ai.api_key":          "k",
		"ai.base_url":         modelServer.URL + "/v1",
		"ai.model":            "m1",
		"ai.summary_language": "zh-CN",
	}
	settingsRepo := repositorymock.NewMockSettingsRepository(ctrl)
	settingsRepo.EXPECT().Get(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, key string) (*model.Setting, error) {
			v, ok := settingsData[key]
			if !ok {
				return nil, nil
			}
			return &model.Setting{Key: key, Value: v}, nil
		},
	).AnyTimes()
	settingsRepo.EXPECT().GetByPrefix(gomock.Any(), "ai.").DoAndReturn(
		func(_ context.Context, _ string) ([]model.Setting, error) {
			out := make([]model.Setting, 0, len(settingsData))
			for k, v := range settingsData {
				out = append(out, model.Setting{Key: k, Value: v})
			}
			return out, nil
		},
	).AnyTimes()

	title := "测试标题"
	entryRepo := repositorymock.NewMockEntryRepository(ctrl)
	entryRepo.EXPECT().GetByID(gomock.Any(), int64(123)).Return(model.Entry{
		ID: 123, Title: &title, Content: &full,
	}, nil).Times(1)

	summaryRepo := repositorymock.NewMockAISummaryRepository(ctrl)
	summaryRepo.EXPECT().Get(gomock.Any(), int64(123), false, "zh-CN").Return(nil, nil)
	summaryRepo.EXPECT().UpsertStatus(gomock.Any(), int64(123), false, "zh-CN", gomock.Any(), gomock.Any(), gomock.Any(), gomock.Any()).Return(nil).AnyTimes()
	summaryRepo.EXPECT().Save(gomock.Any(), int64(123), false, "zh-CN", "FULL_CONTENT_SUMMARY").Return(nil).Times(1)

	svc := service.NewAIServiceWithFeedContext(
		summaryRepo,
		repositorymock.NewMockAITranslationRepository(ctrl),
		repositorymock.NewMockAIListTranslationRepository(ctrl),
		settingsRepo,
		ai.NewRateLimiter(100),
		entryRepo,
		nil,
	)
	h := handler.NewAIHandler(svc)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"entryId": "123",
		"content": truncated,
		"title":   title,
	}
	req := newJSONRequest(http.MethodPost, "/ai/summarize", reqBody)
	c, rec := newTestContext(e, req)

	err := h.Summarize(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), "FULL_CONTENT_SUMMARY", "响应流应是基于全文生成的摘要")
	require.NotContains(t, rec.Body.String(), "TRUNCATED_SUMMARY")

	mu.Lock()
	defer mu.Unlock()
	require.NotEmpty(t, bodies)
	require.Contains(t, bodies[0], "E2E_TAIL_MARKER", "送到模型的必须是回库取的全文")
}
