package handler_test

import (
	"errors"
	"net/http"
	"testing"

	"krss/backend/internal/handler"
	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/service/mock"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"
)

func TestAIHandler_WarmEntryBriefs_QueuesAndSkips(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	// 101 已有缓存（alreadyReady=true），102 新起任务，坏 id 跳过，103 失败跳过
	mockService.EXPECT().WarmEntryBrief(gomock.Any(), int64(101)).Return(true, nil)
	mockService.EXPECT().WarmEntryBrief(gomock.Any(), int64(102)).Return(false, nil)
	mockService.EXPECT().WarmEntryBrief(gomock.Any(), int64(103)).Return(false, errors.New("boom"))

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/briefs/warm", map[string]any{
		"entryIds": []string{"101", "bad", "102", "103"},
	})
	c, rec := newTestContext(e, req)

	err := h.WarmEntryBriefs(c)
	require.NoError(t, err)

	var resp handler.BriefWarmResponse
	assertJSONResponse(t, rec, http.StatusAccepted, &resp)
	require.Equal(t, 1, resp.Queued)
}

func TestAIHandler_WarmEntryBriefs_TooMany(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	ids := make([]string, 201)
	for i := range ids {
		ids[i] = "1"
	}
	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/briefs/warm", map[string]any{"entryIds": ids})
	c, rec := newTestContext(e, req)

	err := h.WarmEntryBriefs(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestAIHandler_CachedEntryBriefs_ReturnsItems(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	mockService.EXPECT().GetSummaryLanguage(gomock.Any()).Return("zh-CN")
	mockService.EXPECT().GetEntryBriefs(gomock.Any(), []int64{42, 43}).Return(map[int64]model.EntryBrief{
		42: {EntryID: 42, Language: "zh-CN", Brief: "推荐 FreshRSS：开源自托管 RSS 阅读器。", Status: "ready", Provider: "我的中转", Model: "m1"},
		43: {EntryID: 43, Language: "zh-CN", Status: "failed", Error: "boom"},
	}, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/briefs/batch", map[string]any{
		"entryIds": []string{"42", "43", "x"},
	})
	c, rec := newTestContext(e, req)

	err := h.CachedEntryBriefs(c)
	require.NoError(t, err)

	var resp handler.BatchEntryBriefResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "zh-CN", resp.Language)
	require.Len(t, resp.Briefs, 2)
	require.Equal(t, "推荐 FreshRSS：开源自托管 RSS 阅读器。", resp.Briefs["42"].Brief)
	require.Equal(t, "ready", resp.Briefs["42"].Status)
	require.Equal(t, "failed", resp.Briefs["43"].Status)
	require.Equal(t, "boom", resp.Briefs["43"].Error)
}

func TestAIHandler_CachedEntryBriefs_Empty(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	mockService.EXPECT().GetSummaryLanguage(gomock.Any()).Return("zh-CN")
	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/briefs/batch", map[string]any{"entryIds": []string{}})
	c, rec := newTestContext(e, req)

	err := h.CachedEntryBriefs(c)
	require.NoError(t, err)

	var resp handler.BatchEntryBriefResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Empty(t, resp.Briefs)
}

func TestAIHandler_RegenerateEntryBrief(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	mockService.EXPECT().RegenerateEntryBrief(gomock.Any(), int64(42)).Return(true, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/briefs/42/regenerate", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"entryId": "42"})

	err := h.RegenerateEntryBrief(c)
	require.NoError(t, err)

	var resp handler.BriefWarmResponse
	assertJSONResponse(t, rec, http.StatusAccepted, &resp)
	require.Equal(t, 1, resp.Queued)
}

func TestAIHandler_RegenerateEntryBrief_InvalidID(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockAIService(ctrl)
	h := handler.NewAIHandlerHelper(mockService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/briefs/abc/regenerate", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"entryId": "abc"})

	err := h.RegenerateEntryBrief(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}
