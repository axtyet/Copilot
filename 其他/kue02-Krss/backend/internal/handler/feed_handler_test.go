package handler_test

import (
	"context"
	"krss/backend/internal/handler"
	"net/http"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/service"
	"krss/backend/internal/service/mock"
)

func TestFeedHandler_Create_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"url":      "https://example.com/feed.xml",
		"folderId": "123",
		"type":     "article",
	}
	req := newJSONRequest(http.MethodPost, "/feeds", reqBody)
	c, rec := newTestContext(e, req)

	expectedFeed := model.Feed{
		ID:    1,
		Title: "Example Feed",
		URL:   "https://example.com/feed.xml",
	}

	mockService.EXPECT().
		Add(gomock.Any(), "https://example.com/feed.xml", gomock.Any(), "", "article", false).
		Return(expectedFeed, nil)

	err := h.Create(c)
	require.NoError(t, err)

	var resp handler.FeedResponse
	assertJSONResponse(t, rec, http.StatusCreated, &resp)
	require.Equal(t, "1", resp.ID)
	require.Equal(t, "Example Feed", resp.Title)
}

func TestFeedHandler_Create_Conflict(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"url": "https://example.com/feed.xml",
	}
	req := newJSONRequest(http.MethodPost, "/feeds", reqBody)
	c, rec := newTestContext(e, req)

	conflictErr := &service.FeedConflictError{
		ExistingFeed: model.Feed{ID: 999, Title: "Existing"},
	}

	mockService.EXPECT().
		Add(gomock.Any(), "https://example.com/feed.xml", gomock.Any(), "", "article", false).
		Return(model.Feed{}, conflictErr)

	err := h.Create(c)
	require.NoError(t, err)

	require.Equal(t, http.StatusConflict, rec.Code)
}

func TestFeedHandler_Create_InvalidRequest(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/feeds", map[string]interface{}{})
	c, rec := newTestContext(e, req)

	// Empty URL will be passed to service, which should return an error
	mockService.EXPECT().
		Add(gomock.Any(), "", gomock.Any(), "", "article", false).
		Return(model.Feed{}, service.ErrInvalid)

	err := h.Create(c)
	require.NoError(t, err)

	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestFeedHandler_List_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/feeds", nil)
	c, rec := newTestContext(e, req)

	feeds := []model.Feed{
		{ID: 1, Title: "Feed 1", URL: "https://example.com/1"},
		{ID: 2, Title: "Feed 2", URL: "https://example.com/2"},
	}

	mockService.EXPECT().
		List(gomock.Any(), gomock.Any()).
		Return(feeds, nil)

	err := h.List(c)
	require.NoError(t, err)

	var resp []handler.FeedResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Len(t, resp, 2)
	require.Equal(t, "1", resp[0].ID)
	require.Equal(t, "Feed 1", resp[0].Title)
}

type fakeFeedSyncSourceResolver struct {
	infos map[int64]service.FeedSyncSourceInfo
}

func (f fakeFeedSyncSourceResolver) FeedSyncSources(_ context.Context, _ []int64) map[int64]service.FeedSyncSourceInfo {
	return f.infos
}

func TestFeedHandler_List_IncludesSyncSourceForPluginFeeds(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService).WithFeedSyncSourceResolver(fakeFeedSyncSourceResolver{
		infos: map[int64]service.FeedSyncSourceInfo{
			2: {PluginID: "miniflux", Label: "Miniflux", Icon: "miniflux"},
		},
	})

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/feeds", nil)
	c, rec := newTestContext(e, req)
	feeds := []model.Feed{
		{ID: 1, Title: "RSS", URL: "https://example.com/1", SourceType: model.FeedSourceRSS},
		{ID: 2, Title: "Managed", URL: "https://example.com/2", SourceType: model.FeedSourcePlugin},
	}
	mockService.EXPECT().List(gomock.Any(), gomock.Any()).Return(feeds, nil)

	require.NoError(t, h.List(c))
	var resp []handler.FeedResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Len(t, resp, 2)
	require.Nil(t, resp[0].SyncSource)
	require.NotNil(t, resp[1].SyncSource)
	require.Equal(t, "miniflux", resp[1].SyncSource.PluginID)
	require.Equal(t, "Miniflux", resp[1].SyncSource.Label)
	require.Equal(t, "miniflux", resp[1].SyncSource.Icon)
}

func TestFeedHandler_Update_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"title":                 "Updated Title",
		"summaryPromptReminder": "突出结论",
	}
	req := newJSONRequest(http.MethodPut, "/feeds/123", reqBody)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	reminder := "突出结论"
	updatedFeed := model.Feed{
		ID:                    123,
		Title:                 "Updated Title",
		SummaryPromptReminder: &reminder,
	}

	mockService.EXPECT().
		UpdateFeed(gomock.Any(), gomock.Any()).
		Return(updatedFeed, nil)

	err := h.Update(c)
	require.NoError(t, err)

	var resp handler.FeedResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "123", resp.ID)
	require.Equal(t, "Updated Title", resp.Title)
	require.NotNil(t, resp.SummaryPromptReminder)
	require.Equal(t, "突出结论", *resp.SummaryPromptReminder)
}

// 52-3：空标题不再是 400 —— 语义是「恢复默认名称」，服务端自己算（前端保存按钮因此能点）。
func TestFeedHandler_Update_EmptyTitleRestoresDefault(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPut, "/feeds/123", map[string]interface{}{
		"title":                 "   ",
		"summaryPromptReminder": "突出结论",
	})
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	mockService.EXPECT().
		UpdateFeed(gomock.Any(), gomock.Any()).
		Return(model.Feed{ID: 123, Title: "少数派", Type: "article"}, nil)

	err := h.Update(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), "少数派")
}

func TestFeedHandler_Update_InvalidID(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPut, "/feeds/abc", map[string]interface{}{"title": "X"})
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "abc"})

	require.NoError(t, h.Update(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestFeedHandler_Delete_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodDelete, "/feeds/123", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	mockService.EXPECT().
		Delete(gomock.Any(), int64(123)).
		Return(nil)

	err := h.Delete(c)
	require.NoError(t, err)

	require.Equal(t, http.StatusNoContent, rec.Code)
}

func TestFeedHandler_UpdateType_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"type": "picture",
	}
	req := newJSONRequest(http.MethodPatch, "/feeds/123/type", reqBody)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	mockService.EXPECT().
		UpdateType(gomock.Any(), int64(123), "picture").
		Return(nil)

	err := h.UpdateType(c)
	require.NoError(t, err)

	require.Equal(t, http.StatusNoContent, rec.Code)
}

func TestFeedHandler_DeleteBatch_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"ids": []string{"1", "2", "3"},
	}
	req := newJSONRequest(http.MethodDelete, "/feeds", reqBody)
	c, rec := newTestContext(e, req)

	mockService.EXPECT().
		DeleteBatch(gomock.Any(), []int64{1, 2, 3}).
		Return(nil)

	err := h.DeleteBatch(c)
	require.NoError(t, err)

	require.Equal(t, http.StatusNoContent, rec.Code)
}

func TestFeedHandler_RefreshAll_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/feeds/refresh", nil)
	c, rec := newTestContext(e, req)

	// 现在刷新是后台跑的：接口立刻回 204，进度由 GET /feeds/refresh 报
	mockRefreshService.EXPECT().IsRefreshing().Return(false)

	done := make(chan struct{})
	mockRefreshService.EXPECT().
		RefreshAll(gomock.Any()).
		DoAndReturn(func(context.Context) error {
			close(done)
			return nil
		})

	err := h.RefreshAll(c)
	require.NoError(t, err)

	require.Equal(t, http.StatusNoContent, rec.Code)

	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("后台刷新没有被触发")
	}
}

func TestFeedHandler_RefreshAll_AlreadyRefreshing(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/feeds/refresh", nil)
	c, rec := newTestContext(e, req)

	mockRefreshService.EXPECT().IsRefreshing().Return(true)

	err := h.RefreshAll(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusConflict, rec.Code)
}

func TestFeedHandler_Preview_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/feeds/preview?url=https://example.com/feed.xml", nil)
	c, rec := newTestContext(e, req)

	siteURL := "https://example.com"
	preview := service.FeedPreview{
		Title:   "Example Feed",
		SiteURL: &siteURL,
	}

	mockService.EXPECT().
		Preview(gomock.Any(), "https://example.com/feed.xml").
		Return(preview, nil)

	err := h.Preview(c)
	require.NoError(t, err)

	var resp handler.FeedPreviewResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "Example Feed", resp.Title)
}

// 拖动排序：Update 请求体带可选 sortOrder，应原样透传给 service。
func TestFeedHandler_Update_WithSortOrder(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPut, "/feeds/123", map[string]interface{}{
		"title":     "New Title",
		"sortOrder": 7,
	})
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	var gotSort *int64
	mockService.EXPECT().
		UpdateFeed(gomock.Any(), gomock.Any()).
		DoAndReturn(func(_ context.Context, in service.FeedUpdateInput) (model.Feed, error) {
			gotSort = in.SortOrder
			return model.Feed{ID: 123, Title: "New Title", SortOrder: 7}, nil
		})

	err := h.Update(c)
	require.NoError(t, err)
	require.NotNil(t, gotSort)
	require.Equal(t, int64(7), *gotSort)

	var resp handler.FeedResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "New Title", resp.Title)
	require.Equal(t, 7, resp.SortOrder)
}

func TestFeedHandler_GetStats_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/feeds/123/stats", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	latest := "2026-12-28T08:00:00Z"
	mockService.EXPECT().
		GetStats(gomock.Any(), int64(123)).
		Return(service.FeedStats{
			LatestEntryAt: &latest,
			EntriesPerDay: 12.4,
			WeeklyCounts:  [4]int{12, 16, 20, 24},
		}, nil)

	require.NoError(t, h.GetStats(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var resp struct {
		LatestEntryAt *string `json:"latestEntryAt"`
		EntriesPerDay float64 `json:"entriesPerDay"`
		WeeklyCounts  []int   `json:"weeklyCounts"`
	}
	parseJSONResponse(t, rec, &resp)
	require.NotNil(t, resp.LatestEntryAt)
	require.Equal(t, "2026-12-28T08:00:00Z", *resp.LatestEntryAt)
	require.Equal(t, 12.4, resp.EntriesPerDay)
	require.Equal(t, []int{12, 16, 20, 24}, resp.WeeklyCounts)
}

func TestFeedHandler_GetStats_NullLatest(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/feeds/7/stats", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "7"})

	mockService.EXPECT().
		GetStats(gomock.Any(), int64(7)).
		Return(service.FeedStats{EntriesPerDay: 0, WeeklyCounts: [4]int{}}, nil)

	require.NoError(t, h.GetStats(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var raw map[string]interface{}
	parseJSONResponse(t, rec, &raw)
	require.Contains(t, raw, "latestEntryAt")
	require.Nil(t, raw["latestEntryAt"])
	require.Equal(t, float64(0), raw["entriesPerDay"])
	require.Equal(t, []interface{}{float64(0), float64(0), float64(0), float64(0)}, raw["weeklyCounts"])
}

func TestFeedHandler_GetStats_NotFound(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/feeds/404/stats", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "404"})

	mockService.EXPECT().
		GetStats(gomock.Any(), int64(404)).
		Return(service.FeedStats{}, service.ErrNotFound)

	require.NoError(t, h.GetStats(c))
	require.Equal(t, http.StatusNotFound, rec.Code)
}

func TestFeedHandler_GetStats_InvalidID(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/feeds/abc/stats", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "abc"})

	require.NoError(t, h.GetStats(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestFeedHandler_UpdateAIOverrides_ArticleMode(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPatch, "/feeds/1/ai", map[string]any{"articleMode": "site"})
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "1"})

	mockService.EXPECT().
		UpdateAIOverrides(gomock.Any(), int64(1), service.KeepTriState(), service.KeepTriState(), gomock.Any(), service.KeepTriState(), service.KeepTriState()).
		DoAndReturn(func(_ context.Context, _ int64, _, _ service.TriStateBool, articleMode service.TriStateString, _, _ service.TriStateBool) (model.Feed, error) {
			require.True(t, articleMode.Set)
			require.NotNil(t, articleMode.Value)
			require.Equal(t, model.ArticleModeSite, *articleMode.Value)
			mode := model.ArticleModeSite
			legacy := false
			return model.Feed{ID: 1, Title: "Site Feed", ArticleMode: &mode, ReaderMode: &legacy}, nil
		})

	require.NoError(t, h.UpdateAIOverrides(c))
	var resp handler.FeedResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.NotNil(t, resp.ArticleMode)
	require.Equal(t, model.ArticleModeSite, *resp.ArticleMode)
	require.NotNil(t, resp.ReaderMode)
	require.False(t, *resp.ReaderMode)
}

func TestFeedHandler_UpdateAIOverrides_LegacyReaderMode(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPatch, "/feeds/1/ai", map[string]any{"readerMode": true})
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "1"})

	mockService.EXPECT().
		UpdateAIOverrides(gomock.Any(), int64(1), service.KeepTriState(), service.KeepTriState(), gomock.Any(), service.KeepTriState(), service.KeepTriState()).
		DoAndReturn(func(_ context.Context, _ int64, _, _ service.TriStateBool, articleMode service.TriStateString, _, _ service.TriStateBool) (model.Feed, error) {
			require.True(t, articleMode.Set)
			require.NotNil(t, articleMode.Value)
			require.Equal(t, model.ArticleModeReader, *articleMode.Value)
			return model.Feed{ID: 1}, nil
		})

	require.NoError(t, h.UpdateAIOverrides(c))
	require.Equal(t, http.StatusOK, rec.Code)
}

func TestFeedHandler_UpdateAIOverrides_ArticleModeLegacyFalseNullAndExplicitClear(t *testing.T) {
	cases := []struct {
		name      string
		body      map[string]any
		wantSet   bool
		wantValue *string
	}{
		{
			name:      "legacy readerMode=false 映射为 rss",
			body:      map[string]any{"readerMode": false},
			wantSet:   true,
			wantValue: strPtr(model.ArticleModeRSS),
		},
		{
			name:      "legacy readerMode=null 清空跟随全局",
			body:      map[string]any{"readerMode": nil},
			wantSet:   true,
			wantValue: nil,
		},
		{
			name:      "articleMode=null 显式清空跟随全局",
			body:      map[string]any{"articleMode": nil},
			wantSet:   true,
			wantValue: nil,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			ctrl := gomock.NewController(t)
			defer ctrl.Finish()

			mockService := mock.NewMockFeedService(ctrl)
			mockRefreshService := mock.NewMockRefreshService(ctrl)
			h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

			e := newTestEcho()
			req := newJSONRequest(http.MethodPatch, "/feeds/1/ai", tc.body)
			c, rec := newTestContext(e, req)
			setPathParams(c, map[string]string{"id": "1"})

			mockService.EXPECT().
				UpdateAIOverrides(gomock.Any(), int64(1), service.KeepTriState(), service.KeepTriState(), gomock.Any(), service.KeepTriState(), service.KeepTriState()).
				DoAndReturn(func(_ context.Context, _ int64, _, _ service.TriStateBool, articleMode service.TriStateString, _, _ service.TriStateBool) (model.Feed, error) {
					require.Equal(t, tc.wantSet, articleMode.Set)
					if tc.wantValue == nil {
						require.Nil(t, articleMode.Value)
					} else {
						require.NotNil(t, articleMode.Value)
						require.Equal(t, *tc.wantValue, *articleMode.Value)
					}
					return model.Feed{ID: 1}, nil
				})

			require.NoError(t, h.UpdateAIOverrides(c))
			require.Equal(t, http.StatusOK, rec.Code)
		})
	}
}

func TestFeedHandler_UpdateAIOverrides_InvalidArticleMode(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPatch, "/feeds/1/ai", map[string]any{"articleMode": "bogus"})
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "1"})

	require.NoError(t, h.UpdateAIOverrides(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}
