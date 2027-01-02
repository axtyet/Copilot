package handler_test

import (
	"context"
	"net/http"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"krss/backend/internal/handler"
	"krss/backend/internal/service"
	"krss/backend/internal/service/mock"
)

// contentType=allview（前端新增一级「全部视图」）必须表现为「不按内容类型过滤」：
// params.ContentType 保持 nil，绝不进入 recommended 分支。
func TestEntryHandler_List_AllviewNoContentTypeFilter(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	var got service.EntryListParams
	mockService.EXPECT().
		List(gomock.Any(), gomock.Any()).
		DoAndReturn(func(_ context.Context, params service.EntryListParams) ([]model.Entry, error) {
			got = params
			title1, title2, title3 := "文章", "视频", "播客"
			return []model.Entry{
				{ID: 1, FeedID: 10, Title: &title1},
				{ID: 2, FeedID: 11, Title: &title2},
				{ID: 3, FeedID: 12, Title: &title3},
			}, nil
		})

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries?contentType=allview&limit=10", nil)
	c, rec := newTestContext(e, req)

	require.NoError(t, h.List(c))

	var resp handler.EntryListResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Len(t, resp.Entries, 3)
	require.Nil(t, got.ContentType, "allview must not filter by content type")
}

// allview 与 starredOnly / feedId / folderId / viewId / unreadOnly / mutedOnly / foldedOnly 组合都正常，
// contentType 一律为 nil。
func TestEntryHandler_List_AllviewWithCombos(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	var got service.EntryListParams
	mockService.EXPECT().
		List(gomock.Any(), gomock.Any()).
		DoAndReturn(func(_ context.Context, params service.EntryListParams) ([]model.Entry, error) {
			got = params
			return nil, nil
		})

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet,
		"/entries?contentType=allview&starredOnly=true&feedId=5&folderId=3&viewId=7&unreadOnly=true&mutedOnly=true&foldedOnly=true&limit=10", nil)
	c, rec := newTestContext(e, req)

	require.NoError(t, h.List(c))
	require.Equal(t, http.StatusOK, rec.Code)

	require.Nil(t, got.ContentType, "allview must not filter by content type")
	require.True(t, got.StarredOnly)
	require.NotNil(t, got.FeedID)
	require.Equal(t, int64(5), *got.FeedID)
	require.NotNil(t, got.FolderID)
	require.Equal(t, int64(3), *got.FolderID)
	require.NotNil(t, got.ViewID)
	require.Equal(t, int64(7), *got.ViewID)
	require.True(t, got.UnreadOnly)
	require.True(t, got.MutedOnly)
	require.True(t, got.IncludeMuted)
	require.True(t, got.FoldedOnly)
}

// count 与 list 同口径：allview 按全部内容类型计数（ContentType=nil）。
func TestEntryHandler_Count_AllviewNoContentTypeFilter(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	var got service.EntryListParams
	mockService.EXPECT().
		Count(gomock.Any(), gomock.Any()).
		DoAndReturn(func(_ context.Context, params service.EntryListParams) (int, error) {
			got = params
			return 321, nil
		})

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries/count?contentType=allview", nil)
	c, rec := newTestContext(e, req)

	require.NoError(t, h.Count(c))

	var resp handler.EntryCountResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, 321, resp.Count)
	require.Nil(t, got.ContentType, "allview must not filter by content type")
}

// mark-read：body contentType=allview 时按未传处理（全类型范围标已读）。
func TestEntryHandler_MarkAllAsRead_AllviewNoContentType(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	mockService.EXPECT().
		MarkAllAsRead(gomock.Any(), gomock.Any(), gomock.Any(), gomock.Any()).
		DoAndReturn(func(_ context.Context, feedID, folderID *int64, contentType *string) error {
			require.Nil(t, feedID)
			require.Nil(t, folderID)
			require.Nil(t, contentType, "allview must not filter by content type")
			return nil
		})

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/entries/mark-read", map[string]interface{}{
		"contentType": "allview",
	})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.MarkAllAsRead(c))
	require.Equal(t, http.StatusNoContent, rec.Code)
}

// mark-read + starredOnly（scoped 路径）：allview 同样归一化成 nil。
func TestEntryHandler_MarkAllAsRead_AllviewScopedNoContentType(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	var got service.EntryListParams
	mockService.EXPECT().
		MarkAllAsReadScoped(gomock.Any(), gomock.Any()).
		DoAndReturn(func(_ context.Context, params service.EntryListParams) error {
			got = params
			return nil
		})

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/entries/mark-read", map[string]interface{}{
		"contentType": "allview",
		"starredOnly": true,
	})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.MarkAllAsRead(c))
	require.Equal(t, http.StatusNoContent, rec.Code)
	require.Nil(t, got.ContentType, "allview must not filter by content type")
	require.True(t, got.StarredOnly)
}

// starred-count：allview 等同不传（空串），按全部类型统计。
func TestEntryHandler_GetStarredCount_Allview(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	mockService.EXPECT().
		GetStarredCount(gomock.Any(), "").
		Return(88, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/starred-count?contentType=allview", nil)
	c, rec := newTestContext(e, req)

	require.NoError(t, h.GetStarredCount(c))

	var resp handler.StarredCountResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, 88, resp.Count)
}

// views matched-feeds：allview 视为不按类型过滤（contentType=nil）。
func TestEntryHandler_ViewMatchedFeeds_AllviewNoFilter(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	mockService.EXPECT().
		ListViewMatchedFeeds(gomock.Any(), int64(12), nil).
		Return([]service.ViewMatchedFeed{{FeedID: 12, FeedTitle: "某订阅", Count: 3}}, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/views/12/matched-feeds?contentType=allview", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "12"})

	require.NoError(t, h.ViewMatchedFeeds(c))

	var resp handler.ViewMatchedFeedsResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Len(t, resp.Feeds, 1)
}

// filters view-counts：allview 时把 nil 传给 CountViewMatches（不把字面量 allview 当 feed type）。
func TestFilterHandler_ViewCounts_AllviewNoFilter(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockFilterService(ctrl)
	h := handler.NewFilterHandlerHelper(mockService)

	mockService.EXPECT().
		CountViewMatches(gomock.Any(), nil).
		Return(map[int64]int{7: 5}, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/filters/view-counts?contentType=allview", nil)
	c, rec := newTestContext(e, req)

	require.NoError(t, h.ViewCounts(c))
	require.Equal(t, http.StatusOK, rec.Code)
}

// 非法 contentType 仍返回 400（list / count / mark-read / matched-feeds / starred-count / view-counts）。
func TestAllviewEntries_InvalidContentTypeStill400(t *testing.T) {
	t.Run("list", func(t *testing.T) {
		ctrl := gomock.NewController(t)
		defer ctrl.Finish()
		mockService := mock.NewMockEntryService(ctrl)
		h := handler.NewEntryHandlerHelper(mockService, nil)
		e := newTestEcho()
		c, rec := newTestContext(e, newJSONRequest(http.MethodGet, "/entries?contentType=bogus", nil))
		require.NoError(t, h.List(c))
		require.Equal(t, http.StatusBadRequest, rec.Code)
	})

	t.Run("count", func(t *testing.T) {
		ctrl := gomock.NewController(t)
		defer ctrl.Finish()
		mockService := mock.NewMockEntryService(ctrl)
		h := handler.NewEntryHandlerHelper(mockService, nil)
		e := newTestEcho()
		c, rec := newTestContext(e, newJSONRequest(http.MethodGet, "/entries/count?contentType=bogus", nil))
		require.NoError(t, h.Count(c))
		require.Equal(t, http.StatusBadRequest, rec.Code)
	})

	t.Run("mark-read", func(t *testing.T) {
		ctrl := gomock.NewController(t)
		defer ctrl.Finish()
		mockService := mock.NewMockEntryService(ctrl)
		h := handler.NewEntryHandlerHelper(mockService, nil)
		e := newTestEcho()
		c, rec := newTestContext(e, newJSONRequest(http.MethodPost, "/entries/mark-read", map[string]interface{}{
			"contentType": "bogus",
		}))
		require.NoError(t, h.MarkAllAsRead(c))
		require.Equal(t, http.StatusBadRequest, rec.Code)
	})

	t.Run("matched-feeds", func(t *testing.T) {
		ctrl := gomock.NewController(t)
		defer ctrl.Finish()
		mockService := mock.NewMockEntryService(ctrl)
		h := handler.NewEntryHandlerHelper(mockService, nil)
		e := newTestEcho()
		c, rec := newTestContext(e, newJSONRequest(http.MethodGet, "/views/12/matched-feeds?contentType=bogus", nil))
		setPathParams(c, map[string]string{"id": "12"})
		require.NoError(t, h.ViewMatchedFeeds(c))
		require.Equal(t, http.StatusBadRequest, rec.Code)
	})

	t.Run("starred-count", func(t *testing.T) {
		ctrl := gomock.NewController(t)
		defer ctrl.Finish()
		mockService := mock.NewMockEntryService(ctrl)
		h := handler.NewEntryHandlerHelper(mockService, nil)
		e := newTestEcho()
		c, rec := newTestContext(e, newJSONRequest(http.MethodGet, "/starred-count?contentType=bogus", nil))
		require.NoError(t, h.GetStarredCount(c))
		require.Equal(t, http.StatusBadRequest, rec.Code)
	})

	t.Run("view-counts", func(t *testing.T) {
		ctrl := gomock.NewController(t)
		defer ctrl.Finish()
		mockService := mock.NewMockFilterService(ctrl)
		h := handler.NewFilterHandlerHelper(mockService)
		e := newTestEcho()
		c, rec := newTestContext(e, newJSONRequest(http.MethodGet, "/filters/view-counts?contentType=bogus", nil))
		require.NoError(t, h.ViewCounts(c))
		require.Equal(t, http.StatusBadRequest, rec.Code)
	})
}

// recommended 行为未变：list / count 仍走 RecommendService 推荐分支。
func TestEntryHandler_RecommendedUnchanged(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	recommend := &fakeRecommendService{
		result: &service.RecommendResult{Entries: []model.Entry{{ID: 1, FeedID: 2}}, Total: 1},
		count:  9,
	}
	h := handler.NewEntryHandlerHelper(mockService, nil).WithRecommend(recommend)

	e := newTestEcho()

	listCtx, listRec := newTestContext(e, newJSONRequest(http.MethodGet, "/entries?contentType=recommended", nil))
	require.NoError(t, h.List(listCtx))
	require.Equal(t, http.StatusOK, listRec.Code)
	require.Equal(t, 1, recommend.listCalls, "contentType=recommended should use recommend service")

	countCtx, countRec := newTestContext(e, newJSONRequest(http.MethodGet, "/entries/count?contentType=recommended", nil))
	require.NoError(t, h.Count(countCtx))
	require.Equal(t, http.StatusOK, countRec.Code)
	require.Equal(t, 1, recommend.countCalls, "contentType=recommended count should use recommend service")
}

// recommended 的 mark-read 仍按推荐候选口径（contentType 原样 "recommended" 传给 service）。
func TestEntryHandler_MarkAllAsRead_RecommendedPreserved(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	mockService.EXPECT().
		MarkAllAsRead(gomock.Any(), gomock.Any(), gomock.Any(), gomock.Any()).
		DoAndReturn(func(_ context.Context, _, _ *int64, contentType *string) error {
			require.NotNil(t, contentType)
			require.Equal(t, "recommended", *contentType)
			return nil
		})

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/entries/mark-read", map[string]interface{}{
		"contentType": "recommended",
	})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.MarkAllAsRead(c))
	require.Equal(t, http.StatusNoContent, rec.Code)
}
