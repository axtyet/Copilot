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

func TestEntryHandler_Search_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries/search?q=steam&limit=20", nil)
	c, rec := newTestContext(e, req)

	title := "Steam 喜+1"
	mockService.EXPECT().
		SearchEntries(gomock.Any(), service.EntrySearchParams{Keyword: "steam", Limit: 20, PrioritizeTitle: true}).
		Return(service.EntrySearchResult{
			Hits:  []service.EntrySearchHit{{Entry: model.Entry{ID: 7, FeedID: 3, Title: &title}, Snippet: "Steam 喜+1 的正文"}},
			Total: 1,
		}, nil)

	err := h.Search(c)
	require.NoError(t, err)

	var resp handler.EntryListResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Len(t, resp.Entries, 1)
	require.Equal(t, "7", resp.Entries[0].ID)
	require.Equal(t, 1, resp.Total)
	require.False(t, resp.HasMore)
	require.Equal(t, "Steam 喜+1 的正文", resp.Entries[0].Snippet)
}

// 范围参数与分页参数要原样传给 service：feedId / unreadOnly / starredOnly / offset
func TestEntryHandler_Search_PassesScopeAndPaging(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries/search?q=steam&limit=10&offset=10&feedId=5&unreadOnly=1&starredOnly=true", nil)
	c, rec := newTestContext(e, req)

	feedID := int64(5)
	title := "x"
	mockService.EXPECT().
		SearchEntries(gomock.Any(), service.EntrySearchParams{
			Keyword: "steam", Limit: 10, Offset: 10, FeedID: &feedID, UnreadOnly: true, StarredOnly: true, PrioritizeTitle: true,
		}).
		Return(service.EntrySearchResult{
			Hits:  []service.EntrySearchHit{{Entry: model.Entry{ID: 1, Title: &title}}},
			Total: 25,
		}, nil)

	err := h.Search(c)
	require.NoError(t, err)

	var resp handler.EntryListResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, 25, resp.Total)
	// offset(10) + len(hits)(1) < total(25) → 还有下一页
	require.True(t, resp.HasMore)
}

// 不带关键词直接 400：否则会退化成「列出全部」
func TestEntryHandler_Search_MissingKeyword(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries/search", nil)
	c, rec := newTestContext(e, req)

	err := h.Search(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

// limit 越界时回落到默认 30（不是报错，也不是照单全收）
func TestEntryHandler_Search_ClampsLimit(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries/search?q=x&limit=9999", nil)
	c, rec := newTestContext(e, req)

	mockService.EXPECT().
		SearchEntries(gomock.Any(), service.EntrySearchParams{Keyword: "x", Limit: 30, PrioritizeTitle: true}).
		Return(service.EntrySearchResult{Hits: []service.EntrySearchHit{}, Total: 0}, nil)

	err := h.Search(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, rec.Code)
}
