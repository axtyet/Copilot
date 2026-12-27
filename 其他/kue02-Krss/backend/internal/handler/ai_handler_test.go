package handler_test

import (
	"errors"
	"net/http"
	"strconv"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/handler"
	"krss/backend/internal/service"
	"krss/backend/internal/service/mock"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"
)

func TestAIHandler_Summarize_CacheHit(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"entryId": "123",
		"content": "test content",
		"title":   "test title",
	}
	req := newJSONRequest(http.MethodPost, "/ai/summarize", reqBody)
	c, rec := newTestContext(e, req)

	cached := &model.AISummary{
		Summary: "cached summary",
	}

	mockService.EXPECT().
		GetCachedSummary(gomock.Any(), int64(123), false).
		Return(cached, nil)

	err := h.Summarize(c)
	require.NoError(t, err)

	var resp handler.SummarizeResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "cached summary", resp.Summary)
	require.True(t, resp.Cached)
}

func TestAIHandler_Summarize_ForceSkipsCache(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"entryId": "123",
		"content": "test content",
		"title":   "test title",
		"force":   true,
	}
	req := newJSONRequest(http.MethodPost, "/ai/summarize", reqBody)
	c, rec := newTestContext(e, req)

	// force 不应读缓存；直接进入重新生成
	textCh := make(chan string, 1)
	textCh <- "fresh summary"
	close(textCh)
	mockService.EXPECT().
		Summarize(gomock.Any(), int64(123), "test content", "test title", false).
		Return(textCh, make(<-chan error), nil)
	mockService.EXPECT().
		SaveSummary(gomock.Any(), int64(123), false, "fresh summary").
		Return(nil)
	mockService.EXPECT().
		FinishSummary(gomock.Any(), int64(123), false, "").
		Return(nil)

	err := h.Summarize(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), "fresh summary")
}

func TestAIHandler_Summarize_InvalidRequest(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"entryId": "123",
	}
	req := newJSONRequest(http.MethodPost, "/ai/summarize", reqBody)
	c, rec := newTestContext(e, req)

	err := h.Summarize(c)
	require.NoError(t, err)

	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestAIHandler_Translate_CacheHit(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"entryId": "123",
		"content": "test content",
		"title":   "test title",
	}
	req := newJSONRequest(http.MethodPost, "/ai/translate", reqBody)
	c, rec := newTestContext(e, req)

	cached := &model.AITranslation{
		Content: "translated content",
	}

	mockService.EXPECT().
		GetCachedTranslation(gomock.Any(), int64(123), false).
		Return(cached, nil)

	err := h.Translate(c)
	require.NoError(t, err)

	var resp handler.TranslateResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "translated content", resp.Content)
	require.True(t, resp.Cached)
}

func TestAIHandler_TranslateBatch_InvalidRequest(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"articles": []interface{}{},
	}
	req := newJSONRequest(http.MethodPost, "/ai/translate/batch", reqBody)
	c, rec := newTestContext(e, req)

	err := h.TranslateBatch(c)
	require.NoError(t, err)

	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestAIHandler_TranslateBatch_TooManyArticles(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	// Create 101 articles to exceed the limit
	articles := make([]map[string]string, 101)
	for i := range articles {
		articles[i] = map[string]string{"id": "1", "title": "test", "summary": "test"}
	}

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"articles": articles,
	}
	req := newJSONRequest(http.MethodPost, "/ai/translate/batch", reqBody)
	c, rec := newTestContext(e, req)

	err := h.TranslateBatch(c)
	require.NoError(t, err)

	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestAIHandler_TranslateBatch_InvalidJSON(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	req := newJSONRequestRaw(http.MethodPost, "/ai/translate/batch", "{invalid json")
	c, rec := newTestContext(e, req)

	err := h.TranslateBatch(c)
	require.NoError(t, err)

	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestAIHandler_TranslateBatch_ServiceError(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"articles": []map[string]string{
			{"id": "1", "title": "Test", "summary": "Summary"},
		},
	}
	req := newJSONRequest(http.MethodPost, "/ai/translate/batch", reqBody)
	c, rec := newTestContext(e, req)

	mockService.EXPECT().
		TranslateBatch(gomock.Any(), gomock.Any()).
		Return(nil, nil, errors.New("service error"))

	err := h.TranslateBatch(c)
	require.NoError(t, err)

	require.Equal(t, http.StatusInternalServerError, rec.Code)
}

func TestAIHandler_TranslateBatch_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"articles": []map[string]string{
			{"id": "1", "title": "Test", "summary": "Summary"},
		},
	}
	req := newJSONRequest(http.MethodPost, "/ai/translate/batch", reqBody)
	c, rec := newTestContext(e, req)

	resultChan := make(chan service.BatchTranslateResult, 1)
	title := "Translated Title"
	summary := "Translated Summary"
	resultChan <- service.BatchTranslateResult{
		ID:      "1",
		Title:   &title,
		Summary: &summary,
		Cached:  true,
	}
	close(resultChan)

	errChan := make(chan error)
	close(errChan)

	mockService.EXPECT().
		TranslateBatch(gomock.Any(), gomock.Any()).
		Return((<-chan service.BatchTranslateResult)(resultChan), (<-chan error)(errChan), nil)

	err := h.TranslateBatch(c)
	require.NoError(t, err)

	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Header().Get("Content-Type"), "application/x-ndjson")
	require.Contains(t, rec.Body.String(), "Translated Title")
}

func TestAIHandler_ClearCache_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodDelete, "/ai/cache", nil)
	c, rec := newTestContext(e, req)

	mockService.EXPECT().
		ClearAllCache(gomock.Any()).
		Return(int64(10), int64(5), int64(3), nil)
	mockService.EXPECT().
		ClearAllBriefs(gomock.Any()).
		Return(int64(4), nil)

	err := h.ClearCache(c)
	require.NoError(t, err)

	var resp handler.ClearCacheResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, int64(10), resp.Summaries)
	require.Equal(t, int64(4), resp.EntryBriefs)
	require.Equal(t, int64(5), resp.Translations)
	require.Equal(t, int64(3), resp.ListTranslations)
}

func TestAIHandler_Summarize_StreamResponse(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	// Mock service return nil (cache miss)
	mockService.EXPECT().
		GetCachedSummary(gomock.Any(), int64(123), false).
		Return(nil, nil)

	// Mock service return channel
	resultChan := make(chan string, 3)
	resultChan <- "First chunk"
	resultChan <- "Second chunk"
	resultChan <- "Final chunk"
	close(resultChan)

	mockService.EXPECT().
		Summarize(gomock.Any(), gomock.Any(), gomock.Any(), gomock.Any(), gomock.Any()).
		Return(resultChan, make(<-chan error), nil)

	mockService.EXPECT().
		SaveSummary(gomock.Any(), int64(123), false, "First chunkSecond chunkFinal chunk").
		Return(nil)
	mockService.EXPECT().
		FinishSummary(gomock.Any(), int64(123), false, "").
		Return(nil)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"entryId": "123",
		"content": "test content",
		"title":   "test title",
	}
	req := newJSONRequest(http.MethodPost, "/ai/summarize", reqBody)
	c, rec := newTestContext(e, req)

	err := h.Summarize(c)
	require.NoError(t, err)

	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Header().Get("Content-Type"), "text/event-stream")

	body := rec.Body.String()
	require.Contains(t, body, "First chunk")
	require.Contains(t, body, "Second chunk")
	require.Contains(t, body, "Final chunk")
}

func TestAIHandler_Summarize_StreamErrorFallsBackToLocal(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	mockService.EXPECT().
		GetCachedSummary(gomock.Any(), int64(123), false).
		Return(nil, nil)

	textCh := make(chan string)
	close(textCh)
	errCh := make(chan error, 1)
	errCh <- errors.New("upstream failed")

	mockService.EXPECT().
		Summarize(gomock.Any(), gomock.Any(), gomock.Any(), gomock.Any(), gomock.Any()).
		Return(textCh, errCh, nil)
	mockService.EXPECT().
		SummarizeLocal(gomock.Any(), int64(123), "test content", "test title", false).
		Return("本地兜底摘要", nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/summarize", map[string]interface{}{
		"entryId": "123",
		"content": "test content",
		"title":   "test title",
	})
	c, rec := newTestContext(e, req)

	err := h.Summarize(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Header().Get("Content-Type"), "text/event-stream")
	require.Contains(t, rec.Body.String(), "本地兜底摘要")
	require.NotContains(t, rec.Body.String(), "event: error")
}

func TestAIHandler_Translate_StreamResponse(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	// Mock service return nil (cache miss)
	mockService.EXPECT().
		GetCachedTranslation(gomock.Any(), int64(123), false).
		Return(nil, nil)

	// Mock service return channel
	resultChan := make(chan service.TranslateBlockResult, 2)
	resultChan <- service.TranslateBlockResult{Index: 0, HTML: "Translated chunk 1"}
	resultChan <- service.TranslateBlockResult{Index: 1, HTML: "Translated chunk 2"}
	close(resultChan)

	mockService.EXPECT().
		TranslateBlocks(gomock.Any(), gomock.Any(), gomock.Any(), gomock.Any(), gomock.Any()).
		Return([]service.TranslateBlockInfo{{Index: 0}, {Index: 1}}, resultChan, make(<-chan error), nil)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"entryId": "123",
		"content": "test content",
		"title":   "test title",
	}
	req := newJSONRequest(http.MethodPost, "/ai/translate", reqBody)
	c, rec := newTestContext(e, req)

	err := h.Translate(c)
	require.NoError(t, err)

	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Header().Get("Content-Type"), "text/event-stream")

	body := rec.Body.String()
	require.Contains(t, body, "data: {\"index\":0,\"html\":\"Translated chunk 1\"}")
	require.Contains(t, body, "data: {\"index\":1,\"html\":\"Translated chunk 2\"}")
}

func TestAIHandler_Summarize_ServiceError(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	mockService.EXPECT().
		GetCachedSummary(gomock.Any(), int64(123), false).
		Return(nil, nil)

	mockService.EXPECT().
		Summarize(gomock.Any(), gomock.Any(), gomock.Any(), gomock.Any(), gomock.Any()).
		Return(nil, nil, errors.New("AI service error"))
	mockService.EXPECT().
		SummarizeLocal(gomock.Any(), int64(123), "test content", "test title", false).
		Return("", errors.New("local error"))

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"entryId": "123",
		"content": "test content",
		"title":   "test title",
	}
	req := newJSONRequest(http.MethodPost, "/ai/summarize", reqBody)
	c, rec := newTestContext(e, req)

	err := h.Summarize(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusInternalServerError, rec.Code)
	require.Contains(t, rec.Body.String(), "local error", "response should expose the real local fallback failure reason")
}

func TestAIHandler_Summarize_FallsBackToLocal(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	mockService.EXPECT().
		GetCachedSummary(gomock.Any(), int64(123), false).
		Return(nil, nil)
	mockService.EXPECT().
		Summarize(gomock.Any(), gomock.Any(), gomock.Any(), gomock.Any(), gomock.Any()).
		Return(nil, nil, errors.New("AI model is not configured"))
	mockService.EXPECT().
		SummarizeLocal(gomock.Any(), int64(123), "test content", "test title", false).
		Return("本地基础摘要", nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/summarize", map[string]interface{}{
		"entryId": "123",
		"content": "test content",
		"title":   "test title",
	})
	c, rec := newTestContext(e, req)

	err := h.Summarize(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Header().Get("Content-Type"), "application/json")
	require.Contains(t, rec.Body.String(), "本地基础摘要")
}

func TestAIHandler_Translate_InvalidRequest(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"entryId": "123",
		// missing content and title
	}
	req := newJSONRequest(http.MethodPost, "/ai/translate", reqBody)
	c, rec := newTestContext(e, req)

	err := h.Translate(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestAIHandler_Translate_ServiceError(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	mockService.EXPECT().
		GetCachedTranslation(gomock.Any(), int64(123), false).
		Return(nil, nil)

	mockService.EXPECT().
		TranslateBlocks(gomock.Any(), gomock.Any(), gomock.Any(), gomock.Any(), gomock.Any()).
		Return(nil, nil, nil, errors.New("AI service error"))

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"entryId": "123",
		"content": "test content",
		"title":   "test title",
	}
	req := newJSONRequest(http.MethodPost, "/ai/translate", reqBody)
	c, rec := newTestContext(e, req)

	err := h.Translate(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusInternalServerError, rec.Code)
}

func TestAIHandler_ClearCache_Error(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodDelete, "/ai/cache", nil)
	c, rec := newTestContext(e, req)

	mockService.EXPECT().
		ClearAllCache(gomock.Any()).
		Return(int64(0), int64(0), int64(0), errors.New("cache clear error"))

	err := h.ClearCache(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusInternalServerError, rec.Code)
}

func TestAIHandler_Summarize_InvalidJSON(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	req := newJSONRequestRaw(http.MethodPost, "/ai/summarize", "{invalid json")
	c, rec := newTestContext(e, req)

	err := h.Summarize(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestAIHandler_Translate_InvalidJSON(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	req := newJSONRequestRaw(http.MethodPost, "/ai/translate", "{invalid json")
	c, rec := newTestContext(e, req)

	err := h.Translate(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestAIHandler_Summarize_CacheLookupError_ContinuesWithService(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	// Cache lookup fails, but handler continues with service call
	mockService.EXPECT().
		GetCachedSummary(gomock.Any(), int64(123), false).
		Return(nil, errors.New("cache lookup error"))

	// Handler continues to call Summarize after cache error
	resultChan := make(chan string, 1)
	resultChan <- "Summary content"
	close(resultChan)

	mockService.EXPECT().
		Summarize(gomock.Any(), int64(123), "test content", "test title", false).
		Return(resultChan, make(<-chan error), nil)

	mockService.EXPECT().
		SaveSummary(gomock.Any(), int64(123), false, "Summary content").
		Return(nil)
	mockService.EXPECT().
		FinishSummary(gomock.Any(), int64(123), false, "").
		Return(nil)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"entryId": "123",
		"content": "test content",
		"title":   "test title",
	}
	req := newJSONRequest(http.MethodPost, "/ai/summarize", reqBody)
	c, rec := newTestContext(e, req)

	err := h.Summarize(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, rec.Code)
}

func TestAIHandler_Translate_CacheLookupError_ContinuesWithService(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	// Cache lookup fails, but handler continues with service call
	mockService.EXPECT().
		GetCachedTranslation(gomock.Any(), int64(123), false).
		Return(nil, errors.New("cache lookup error"))

	// Handler continues to call TranslateBlocks after cache error
	resultChan := make(chan service.TranslateBlockResult, 1)
	resultChan <- service.TranslateBlockResult{Index: 0, HTML: "Translated"}
	close(resultChan)

	mockService.EXPECT().
		TranslateBlocks(gomock.Any(), int64(123), "test content", "test title", false).
		Return([]service.TranslateBlockInfo{{Index: 0}}, resultChan, make(<-chan error), nil)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"entryId": "123",
		"content": "test content",
		"title":   "test title",
	}
	req := newJSONRequest(http.MethodPost, "/ai/translate", reqBody)
	c, rec := newTestContext(e, req)

	err := h.Translate(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, rec.Code)
}

// ── 54-1：批量读已缓存译文 ─────────────────────────────────────────────

func TestAIHandler_CachedTranslations_HitAndMiss(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	// 123 有缓存、456 没缓存（不返回）
	mockService.EXPECT().
		GetCachedTranslations(gomock.Any(), []int64{123, 456}, false).
		Return(map[int64]string{123: "<p>译文</p>"}, nil)
	mockService.EXPECT().
		GetTranslationStatuses(gomock.Any(), []int64{123, 456}, false).
		Return(map[int64]model.AITranslationStatus{123: {Status: "done"}}, nil)
	mockService.EXPECT().
		GetSummaryStatuses(gomock.Any(), []int64{123, 456}, false).
		Return(map[int64]model.AISummaryStatus{}, nil)
	mockService.EXPECT().
		GetSummaryLanguage(gomock.Any()).
		Return("zh-CN")

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/translations/batch", map[string]interface{}{
		"entryIds":      []string{"123", "456"},
		"isReadability": false,
	})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.CachedTranslations(c))

	var resp handler.BatchCachedTranslationResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "<p>译文</p>", resp.Translations["123"].Content)
	require.NotContains(t, resp.Translations, "456")
	require.Equal(t, "zh-CN", resp.Language)
	require.Equal(t, "done", resp.Statuses["123"].Status)
	require.NotContains(t, resp.Statuses, "456")
}

func TestAIHandler_CachedTranslations_EmptyIDsIsOK(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	// 空列表不该打 service（列表刚打开时前端就会发这一发）
	mockService.EXPECT().
		GetSummaryLanguage(gomock.Any()).
		Return("zh-CN")

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/translations/batch", map[string]interface{}{
		"entryIds": []string{},
	})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.CachedTranslations(c))

	var resp handler.BatchCachedTranslationResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Empty(t, resp.Translations)
}

func TestAIHandler_CachedTranslations_SkipsInvalidIDs(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	// 坏 id 被跳过，只有合法 id 进 service
	mockService.EXPECT().
		GetCachedTranslations(gomock.Any(), []int64{123}, true).
		Return(map[int64]string{123: "translated"}, nil)
	mockService.EXPECT().
		GetTranslationStatuses(gomock.Any(), []int64{123}, true).
		Return(map[int64]model.AITranslationStatus{123: {Status: "translating"}}, nil)
	mockService.EXPECT().
		GetSummaryStatuses(gomock.Any(), []int64{123}, true).
		Return(map[int64]model.AISummaryStatus{}, nil)
	mockService.EXPECT().
		GetSummaryLanguage(gomock.Any()).
		Return("zh-CN")

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/translations/batch", map[string]interface{}{
		"entryIds":      []string{"123", "not-a-number"},
		"isReadability": true,
	})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.CachedTranslations(c))

	var resp handler.BatchCachedTranslationResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "translated", resp.Translations["123"].Content)
}

func TestAIHandler_CachedTranslations_TooManyIDs(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	ids := make([]string, 0, 201)
	for i := 0; i < 201; i++ {
		ids = append(ids, strconv.Itoa(i+1))
	}

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/translations/batch", map[string]interface{}{
		"entryIds": ids,
	})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.CachedTranslations(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestAIHandler_CachedTranslations_ServiceError(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	mockService.EXPECT().
		GetCachedTranslations(gomock.Any(), []int64{123}, false).
		Return(nil, errors.New("db down"))

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/translations/batch", map[string]interface{}{
		"entryIds": []string{"123"},
	})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.CachedTranslations(c))
	require.Equal(t, http.StatusInternalServerError, rec.Code)
}

func TestAIHandler_CachedTranslations_InvalidBody(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	req := newJSONRequestRaw(http.MethodPost, "/ai/translations/batch", "{invalid json")
	c, rec := newTestContext(e, req)

	require.NoError(t, h.CachedTranslations(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestAIHandler_CachedTranslations_Statuses(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	// 123 失败（带原因）、456 翻译中/已完成、789 无状态行（不出现）
	mockService.EXPECT().
		GetCachedTranslations(gomock.Any(), []int64{123, 456, 789}, false).
		Return(map[int64]string{456: "done content"}, nil)
	mockService.EXPECT().
		GetTranslationStatuses(gomock.Any(), []int64{123, 456, 789}, false).
		Return(map[int64]model.AITranslationStatus{
			123: {Status: "failed", Error: "通道超时"},
			456: {Status: "done"},
		}, nil)
	mockService.EXPECT().
		GetSummaryStatuses(gomock.Any(), []int64{123, 456, 789}, false).
		Return(map[int64]model.AISummaryStatus{456: {Status: "done", Provider: "deepseek", Model: "deepseek-chat"}}, nil)
	mockService.EXPECT().
		GetSummaryLanguage(gomock.Any()).
		Return("zh-CN")

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/translations/batch", map[string]interface{}{
		"entryIds":      []string{"123", "456", "789"},
		"isReadability": false,
	})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.CachedTranslations(c))

	var resp handler.BatchCachedTranslationResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "failed", resp.Statuses["123"].Status)
	require.Equal(t, "通道超时", resp.Statuses["123"].Error)
	require.Equal(t, "done", resp.Statuses["456"].Status)
	require.NotContains(t, resp.Statuses, "789")
}

func TestAIHandler_CachedTranslations_StatusLookupErrorStillOK(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	// 状态读失败不该拖垮译文本身：仍 200，译文照常返回
	mockService.EXPECT().
		GetCachedTranslations(gomock.Any(), []int64{123}, false).
		Return(map[int64]string{123: "译文"}, nil)
	mockService.EXPECT().
		GetTranslationStatuses(gomock.Any(), []int64{123}, false).
		Return(nil, errors.New("status db down"))
	mockService.EXPECT().
		GetSummaryStatuses(gomock.Any(), []int64{123}, false).
		Return(nil, errors.New("summary status db down"))
	mockService.EXPECT().
		GetSummaryLanguage(gomock.Any()).
		Return("zh-CN")

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/translations/batch", map[string]interface{}{
		"entryIds": []string{"123"},
	})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.CachedTranslations(c))

	var resp handler.BatchCachedTranslationResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "译文", resp.Translations["123"].Content)
	require.Empty(t, resp.Statuses)
}

// ── 问题④：只读缓存摘要 GET /api/ai/summaries/:entryId ──────────────────

func TestAIHandler_GetCachedSummary_Hit(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	mockService.EXPECT().
		GetCachedSummary(gomock.Any(), int64(123), false).
		Return(&model.AISummary{Summary: "已缓存的摘要"}, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/ai/summaries/123?isReadability=false", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"entryId": "123"})

	require.NoError(t, h.GetCachedSummary(c))

	var resp handler.SummarizeResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "已缓存的摘要", resp.Summary)
	require.True(t, resp.Cached)
}

func TestAIHandler_GetCachedSummary_ReadabilityHit(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	mockService.EXPECT().
		GetCachedSummary(gomock.Any(), int64(123), true).
		Return(&model.AISummary{Summary: "readability summary"}, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/ai/summaries/123?isReadability=true", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"entryId": "123"})

	require.NoError(t, h.GetCachedSummary(c))
	require.Equal(t, http.StatusOK, rec.Code)
}

func TestAIHandler_GetCachedSummary_NoContent(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	mockService.EXPECT().
		GetCachedSummary(gomock.Any(), int64(123), false).
		Return(nil, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/ai/summaries/123", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"entryId": "123"})

	require.NoError(t, h.GetCachedSummary(c))
	require.Equal(t, http.StatusNoContent, rec.Code)
}

func TestAIHandler_GetCachedSummary_InvalidID(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/ai/summaries/not-a-number", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"entryId": "not-a-number"})

	require.NoError(t, h.GetCachedSummary(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestAIHandler_GetCachedSummary_InvalidIsReadability(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/ai/summaries/123?isReadability=maybe", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"entryId": "123"})

	require.NoError(t, h.GetCachedSummary(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestAIHandler_GetCachedSummary_ServiceError(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	mockService.EXPECT().
		GetCachedSummary(gomock.Any(), int64(123), false).
		Return(nil, errors.New("db down"))

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/ai/summaries/123", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"entryId": "123"})

	require.NoError(t, h.GetCachedSummary(c))
	require.Equal(t, http.StatusInternalServerError, rec.Code)
}
