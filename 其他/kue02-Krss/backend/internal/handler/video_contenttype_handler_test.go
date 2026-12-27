package handler_test

import (
	"net/http"
	"testing"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/handler"
	"krss/backend/internal/service"
	"krss/backend/internal/service/mock"
)

// 用户 2026-11-30：video 作为一级内容类型，后端所有内容类型校验都要接受它。
// 这里覆盖 feed / folder 的创建与改类型，以及 entry 的列表 / 计数 / 标记已读 / 视图命中订阅。

func TestFeedHandler_Create_VideoType(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"url":  "https://example.com/feed.xml",
		"type": "video",
	}
	req := newJSONRequest(http.MethodPost, "/feeds", reqBody)
	c, rec := newTestContext(e, req)

	mockService.EXPECT().
		Add(gomock.Any(), "https://example.com/feed.xml", gomock.Any(), "", "video", false).
		Return(model.Feed{ID: 1, Title: "Video Feed", URL: "https://example.com/feed.xml", Type: "video"}, nil)

	err := h.Create(c)
	require.NoError(t, err)

	var resp handler.FeedResponse
	assertJSONResponse(t, rec, http.StatusCreated, &resp)
	require.Equal(t, "1", resp.ID)
	require.Equal(t, "Video Feed", resp.Title)
}

func TestFeedHandler_Create_InvalidType(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"url":  "https://example.com/feed.xml",
		"type": "bogus",
	}
	req := newJSONRequest(http.MethodPost, "/feeds", reqBody)
	c, rec := newTestContext(e, req)

	// 非法类型在参数校验阶段即被拒，不会调用 service（无 mock 期望，被调用会失败）。
	err := h.Create(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestFeedHandler_UpdateType_Video(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	reqBody := map[string]interface{}{"type": "video"}
	req := newJSONRequest(http.MethodPatch, "/feeds/123/type", reqBody)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	mockService.EXPECT().
		UpdateType(gomock.Any(), int64(123), "video").
		Return(nil)

	err := h.UpdateType(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusNoContent, rec.Code)
}

func TestFeedHandler_UpdateType_Invalid(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFeedService(ctrl)
	mockRefreshService := mock.NewMockRefreshService(ctrl)
	h := handler.NewFeedHandlerHelper(mockService, mockRefreshService)

	e := newTestEcho()
	reqBody := map[string]interface{}{"type": "bogus"}
	req := newJSONRequest(http.MethodPatch, "/feeds/123/type", reqBody)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	err := h.UpdateType(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestFolderHandler_Create_VideoType(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFolderService(ctrl)
	h := handler.NewFolderHandlerHelper(mockService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"name": "Video Folder",
		"type": "video",
	}
	req := newJSONRequest(http.MethodPost, "/folders", reqBody)
	c, rec := newTestContext(e, req)

	mockService.EXPECT().
		Create(gomock.Any(), "Video Folder", gomock.Any(), "video").
		Return(model.Folder{ID: 1, Name: "Video Folder", Type: "video"}, nil)

	err := h.Create(c)
	require.NoError(t, err)

	var resp handler.FolderResponse
	assertJSONResponse(t, rec, http.StatusCreated, &resp)
	require.Equal(t, "1", resp.ID)
	require.Equal(t, "Video Folder", resp.Name)
}

func TestFolderHandler_Create_InvalidType(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFolderService(ctrl)
	h := handler.NewFolderHandlerHelper(mockService)

	e := newTestEcho()
	reqBody := map[string]interface{}{
		"name": "Bad Folder",
		"type": "bogus",
	}
	req := newJSONRequest(http.MethodPost, "/folders", reqBody)
	c, rec := newTestContext(e, req)

	err := h.Create(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestFolderHandler_UpdateType_Video(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFolderService(ctrl)
	h := handler.NewFolderHandlerHelper(mockService)

	e := newTestEcho()
	reqBody := map[string]interface{}{"type": "video"}
	req := newJSONRequest(http.MethodPatch, "/folders/123/type", reqBody)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	mockService.EXPECT().
		UpdateType(gomock.Any(), int64(123), "video").
		Return(nil)

	err := h.UpdateType(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusNoContent, rec.Code)
}

func TestFolderHandler_UpdateType_Invalid(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFolderService(ctrl)
	h := handler.NewFolderHandlerHelper(mockService)

	e := newTestEcho()
	reqBody := map[string]interface{}{"type": "bogus"}
	req := newJSONRequest(http.MethodPatch, "/folders/123/type", reqBody)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	err := h.UpdateType(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestEntryHandler_List_VideoContentType(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries?contentType=video", nil)
	c, rec := newTestContext(e, req)

	mockService.EXPECT().
		List(gomock.Any(), gomock.Any()).
		Return([]model.Entry{}, nil)

	err := h.List(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, rec.Code)
}

func TestEntryHandler_Count_VideoContentType(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries/count?contentType=video", nil)
	c, rec := newTestContext(e, req)

	mockService.EXPECT().
		Count(gomock.Any(), gomock.Any()).
		Return(42, nil)

	err := h.Count(c)
	require.NoError(t, err)

	var resp handler.EntryCountResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, 42, resp.Count)
}

func TestEntryHandler_MarkAllAsRead_VideoContentType(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	reqBody := map[string]interface{}{"contentType": "video"}
	req := newJSONRequest(http.MethodPost, "/entries/mark-read", reqBody)
	c, rec := newTestContext(e, req)

	mockService.EXPECT().
		MarkAllAsRead(gomock.Any(), gomock.Any(), gomock.Any(), gomock.Any()).
		Return(nil)

	err := h.MarkAllAsRead(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusNoContent, rec.Code)
}

func TestEntryHandler_ViewMatchedFeeds_VideoContentType(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/views/12/matched-feeds?contentType=video", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "12"})

	mockService.EXPECT().
		ListViewMatchedFeeds(gomock.Any(), int64(12), gomock.Any()).
		Return([]service.ViewMatchedFeed{{FeedID: 12, FeedTitle: "视频订阅", Count: 2}}, nil)

	err := h.ViewMatchedFeeds(c)
	require.NoError(t, err)

	var resp handler.ViewMatchedFeedsResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Len(t, resp.Feeds, 1)
	require.Equal(t, "12", resp.Feeds[0].FeedID)
}
