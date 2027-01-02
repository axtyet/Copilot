package handler_test

import (
	"context"
	"net/http"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"krss/backend/internal/handler"
	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/service"
	"krss/backend/internal/service/mock"
)

type fakeRecommendService struct {
	diag            *service.RecommendDiagnosis
	result          *service.RecommendResult
	count           int
	foldedResult    *service.RecommendFoldedResult
	foldedCount     int
	lastUnreadOnly  bool
	lastQuery       service.RecommendQuery
	feedCounts      map[int64]int
	lastFoldedLimit int
	lastFoldedOff   int
	listCalls       int
	countCalls      int
	foldedListCalls int
	foldedCntCalls  int
}

func (f *fakeRecommendService) ListRecommended(_ context.Context, _, _ int, query service.RecommendQuery) (*service.RecommendResult, error) {
	f.lastQuery = query
	f.lastUnreadOnly = query.UnreadOnly
	f.listCalls++
	return f.result, nil
}

func (f *fakeRecommendService) CountRecommended(_ context.Context, query service.RecommendQuery) (*service.RecommendCountResult, error) {
	f.lastQuery = query
	f.lastUnreadOnly = query.UnreadOnly
	f.countCalls++
	return &service.RecommendCountResult{Total: f.count, FeedCounts: f.feedCounts}, nil
}

func (f *fakeRecommendService) DiagnoseEntry(_ context.Context, _ int64) (*service.RecommendDiagnosis, error) {
	return f.diag, nil
}

func (f *fakeRecommendService) ListRecommendedFolded(_ context.Context, limit, offset int) (*service.RecommendFoldedResult, error) {
	f.lastFoldedLimit = limit
	f.lastFoldedOff = offset
	f.foldedListCalls++
	if f.foldedResult == nil {
		return &service.RecommendFoldedResult{Entries: nil, Total: 0}, nil
	}
	return f.foldedResult, nil
}

func (f *fakeRecommendService) CountRecommendedFolded(_ context.Context) (int, error) {
	f.foldedCntCalls++
	return f.foldedCount, nil
}

func TestEntryHandler_MarkOpened(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/entries/123/open", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	openedAt := time.Now().UTC()
	mockService.EXPECT().MarkOpened(gomock.Any(), int64(123)).Return(2, openedAt, nil)

	require.NoError(t, h.MarkOpened(c))
	var resp handler.OpenEntryResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "123", resp.EntryID)
	require.Equal(t, 2, resp.OpenCount)
	require.NotEmpty(t, resp.OpenedAt)
}

func TestEntryHandler_MarkReadComplete(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/entries/123/read-complete", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	mockService.EXPECT().MarkReadComplete(gomock.Any(), int64(123)).Return(nil)

	require.NoError(t, h.MarkReadComplete(c))
	var resp handler.ReadCompleteResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "123", resp.EntryID)
	require.True(t, resp.ReadCompleted)
	require.True(t, resp.Read)
}

func TestEntryHandler_MarkNotInterested(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/entries/123/not-interested", map[string]bool{"value": true})
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	mockService.EXPECT().MarkNotInterested(gomock.Any(), int64(123), true).Return(nil)

	require.NoError(t, h.MarkNotInterested(c))
	var resp handler.NotInterestedResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "123", resp.EntryID)
	require.True(t, resp.NotInterested)
}

func TestEntryHandler_MarkNotInterested_FalseUndo(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/entries/123/not-interested", map[string]bool{"value": false})
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	mockService.EXPECT().MarkNotInterested(gomock.Any(), int64(123), false).Return(nil)
	require.NoError(t, h.MarkNotInterested(c))
	var resp handler.NotInterestedResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "123", resp.EntryID)
	require.False(t, resp.NotInterested)
}

func TestEntryHandler_MarkNotInterested_InvalidValueType(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/entries/123/not-interested", map[string]any{"value": "yes"})
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	require.NoError(t, h.MarkNotInterested(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestEntryHandler_MarkAllAsRead_Recommended(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/entries/mark-read", map[string]any{"contentType": "recommended"})
	c, rec := newTestContext(e, req)

	ct := "recommended"
	mockService.EXPECT().MarkAllAsRead(gomock.Any(), (*int64)(nil), (*int64)(nil), &ct).Return(nil)
	require.NoError(t, h.MarkAllAsRead(c))
	require.Equal(t, http.StatusNoContent, rec.Code)
}

func TestEntryHandler_MarkNotInterested_MissingValue(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/entries/123/not-interested", map[string]string{})
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	require.NoError(t, h.MarkNotInterested(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestEntryHandler_MarkInterested(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/entries/123/interested", map[string]bool{"value": true})
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	mockService.EXPECT().MarkInterested(gomock.Any(), int64(123), true).Return(nil)

	require.NoError(t, h.MarkInterested(c))
	var resp handler.InterestedResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "123", resp.EntryID)
	require.True(t, resp.Interested)
}

func TestEntryHandler_MarkInterested_FalseUndo(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/entries/123/interested", map[string]bool{"value": false})
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	mockService.EXPECT().MarkInterested(gomock.Any(), int64(123), false).Return(nil)
	require.NoError(t, h.MarkInterested(c))
	var resp handler.InterestedResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "123", resp.EntryID)
	require.False(t, resp.Interested)
}

func TestEntryHandler_MarkInterested_MissingValue(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/entries/123/interested", map[string]string{})
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "123"})

	require.NoError(t, h.MarkInterested(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestEntryHandler_ListRecommended(t *testing.T) {
	mockService := mock.NewMockEntryService(gomock.NewController(t))
	title := "推荐文章"
	entries := []model.Entry{{ID: 1, FeedID: 1, Title: &title}}
	recommend := &fakeRecommendService{result: &service.RecommendResult{
		Entries:        entries,
		Reasons:        map[int64][]service.RecommendReason{1: {{Type: "interest", Label: "符合画像「编程」", Impact: "positive"}}},
		Decided:        1,
		Total:          3,
		CandidateTotal: 3,
		ProfileEmpty:   false,
		Basic:          false,
	}}
	h := handler.NewEntryHandlerHelper(mockService, nil).WithRecommend(recommend)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries?contentType=recommended&limit=10", nil)
	c, rec := newTestContext(e, req)

	require.NoError(t, h.List(c))
	var resp handler.RecommendListResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Len(t, resp.Entries, 1)
	require.Equal(t, "符合画像「编程」", resp.Entries[0].Reasons[0].Label)
	require.NotNil(t, resp.Recommendation)
	require.Equal(t, 3, resp.Recommendation.Total)
	require.Equal(t, 3, resp.Recommendation.CandidateTotal)
	require.Equal(t, 1, resp.Recommendation.Decided)
	require.False(t, resp.Recommendation.Basic)
}

func TestEntryHandler_ListRecommended_TriggersAutoLearnWhenProfileEmpty(t *testing.T) {
	mockService := mock.NewMockEntryService(gomock.NewController(t))
	recommend := &fakeRecommendService{result: &service.RecommendResult{ProfileEmpty: true, Basic: true}}
	learner := &fakeProfileLearner{}
	h := handler.NewEntryHandlerHelper(mockService, nil).WithRecommend(recommend).WithProfileLearner(learner)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries?contentType=recommended&limit=10", nil)
	c, rec := newTestContext(e, req)

	require.NoError(t, h.List(c))
	var resp handler.RecommendListResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, 1, learner.triggered, "无画像时进入推荐视图应触发一次自动学习")
	require.True(t, resp.Recommendation.ProfileEmpty)
}

func TestEntryHandler_ListRecommended_TriggerLearnCheckWhenProfileReady(t *testing.T) {
	mockService := mock.NewMockEntryService(gomock.NewController(t))
	recommend := &fakeRecommendService{result: &service.RecommendResult{ProfileEmpty: false}}
	learner := &fakeProfileLearner{}
	h := handler.NewEntryHandlerHelper(mockService, nil).WithRecommend(recommend).WithProfileLearner(learner)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries?contentType=recommended&limit=10", nil)
	c, _ := newTestContext(e, req)

	require.NoError(t, h.List(c))
	require.Equal(t, 1, learner.triggered, "进入推荐视图总是做一次门槛检查，是否重学由 learner 判断")
}

func TestEntryHandler_CountRecommended(t *testing.T) {
	mockService := mock.NewMockEntryService(gomock.NewController(t))
	recommend := &fakeRecommendService{count: 5, feedCounts: map[int64]int{11: 3, 22: 2}}
	h := handler.NewEntryHandlerHelper(mockService, nil).WithRecommend(recommend)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries/count?contentType=recommended", nil)
	c, rec := newTestContext(e, req)

	require.NoError(t, h.Count(c))
	var resp handler.EntryCountResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, 5, resp.Count)
	require.Equal(t, map[string]int{"11": 3, "22": 2}, resp.FeedCounts, "推荐计数需带各订阅参与条数")
}

func TestEntryHandler_ListRecommended_FeedAndFolderFilters(t *testing.T) {
	mockService := mock.NewMockEntryService(gomock.NewController(t))
	recommend := &fakeRecommendService{result: &service.RecommendResult{
		Entries: []model.Entry{},
		Reasons: map[int64][]service.RecommendReason{},
	}}
	h := handler.NewEntryHandlerHelper(mockService, nil).WithRecommend(recommend)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries?contentType=recommended&feedId=11", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, h.List(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.NotNil(t, recommend.lastQuery.FeedID)
	require.Equal(t, int64(11), *recommend.lastQuery.FeedID)
	require.Nil(t, recommend.lastQuery.FolderID)

	req = newJSONRequest(http.MethodGet, "/entries?contentType=recommended&folderId=7", nil)
	c, rec = newTestContext(e, req)
	require.NoError(t, h.List(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.NotNil(t, recommend.lastQuery.FolderID)
	require.Equal(t, int64(7), *recommend.lastQuery.FolderID)
	require.Nil(t, recommend.lastQuery.FeedID)

	req = newJSONRequest(http.MethodGet, "/entries?contentType=recommended&feedId=bad", nil)
	c, rec = newTestContext(e, req)
	require.NoError(t, h.List(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestEntryHandler_ListRecommended_UnreadOnly(t *testing.T) {
	mockService := mock.NewMockEntryService(gomock.NewController(t))
	recommend := &fakeRecommendService{result: &service.RecommendResult{
		Entries:        []model.Entry{{ID: 1, FeedID: 1}},
		Reasons:        map[int64][]service.RecommendReason{},
		Decided:        2,
		Total:          4,
		CandidateTotal: 7,
	}}
	h := handler.NewEntryHandlerHelper(mockService, nil).WithRecommend(recommend)

	e := newTestEcho()
	// unreadOnly=true：只显示未读候选。
	req := newJSONRequest(http.MethodGet, "/entries?contentType=recommended&unreadOnly=true", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, h.List(c))
	var resp handler.RecommendListResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.True(t, recommend.lastUnreadOnly)
	require.NotNil(t, resp.Recommendation)
	require.Equal(t, 4, resp.Recommendation.Total)
	require.Equal(t, 7, resp.Recommendation.CandidateTotal, "candidateTotal 仍走未读候选口径")
	require.Equal(t, 2, resp.Recommendation.Decided)

	// 未传 unreadOnly（或 false）→ 全部 7 天窗条目。
	req = newJSONRequest(http.MethodGet, "/entries?contentType=recommended", nil)
	c, rec = newTestContext(e, req)
	require.NoError(t, h.List(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.False(t, recommend.lastUnreadOnly)

	req = newJSONRequest(http.MethodGet, "/entries?contentType=recommended&unreadOnly=false", nil)
	c, rec = newTestContext(e, req)
	require.NoError(t, h.List(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.False(t, recommend.lastUnreadOnly)
}

func TestEntryHandler_CountRecommended_UnreadOnly(t *testing.T) {
	mockService := mock.NewMockEntryService(gomock.NewController(t))
	recommend := &fakeRecommendService{count: 9}
	h := handler.NewEntryHandlerHelper(mockService, nil).WithRecommend(recommend)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries/count?contentType=recommended&unreadOnly=true", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, h.Count(c))
	require.True(t, recommend.lastUnreadOnly)
	var resp handler.EntryCountResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, 9, resp.Count)

	req = newJSONRequest(http.MethodGet, "/entries/count?contentType=recommended", nil)
	c, rec = newTestContext(e, req)
	require.NoError(t, h.Count(c))
	require.False(t, recommend.lastUnreadOnly)
	assertJSONResponse(t, rec, http.StatusOK, &resp)
}

func TestEntryHandler_ListRecommended_FoldedOnlyUsesRecommendFoldedQuery(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	title := "被规则折叠的推荐候选"
	recommend := &fakeRecommendService{foldedResult: &service.RecommendFoldedResult{
		Entries: []model.Entry{{ID: 1, FeedID: 1, Title: &title, Folded: true, Read: true}},
		Total:   13,
	}}
	h := handler.NewEntryHandlerHelper(mockService, nil).WithRecommend(recommend)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries?contentType=recommended&unreadOnly=false&foldedOnly=true&limit=10&offset=2", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, h.List(c))
	var resp handler.EntryListResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Len(t, resp.Entries, 1)
	require.Equal(t, 13, resp.Total)
	require.Equal(t, 1, recommend.foldedListCalls, "推荐折叠页脚应走推荐折叠专用查询")
	require.Equal(t, 10, recommend.lastFoldedLimit)
	require.Equal(t, 2, recommend.lastFoldedOff)
	require.Zero(t, recommend.listCalls, "foldedOnly 不应误走推荐主列表分支")
}

func TestEntryHandler_CountRecommended_FoldedOnlyUsesRecommendFoldedQuery(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	recommend := &fakeRecommendService{count: 489, foldedCount: 13}
	h := handler.NewEntryHandlerHelper(mockService, nil).WithRecommend(recommend)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries/count?contentType=recommended&unreadOnly=false&foldedOnly=true", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, h.Count(c))
	var resp handler.EntryCountResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, 13, resp.Count)
	require.Equal(t, 1, recommend.foldedCntCalls, "推荐折叠计数应走推荐折叠专用计数")
	require.Zero(t, recommend.countCalls, "foldedOnly 不应误走推荐主计数分支")
}

// 第二栏星标入口：从推荐视图（contentType=recommended）进入 /starred 时，
// 后端不能落回推荐候选分支 —— 推荐视图混合全部内容类型，按「全部星标」普通列表取数。
func TestEntryHandler_List_RecommendedStarredOnlyUsesPlainStarredList(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	recommend := &fakeRecommendService{result: &service.RecommendResult{
		Entries: []model.Entry{{ID: 1, FeedID: 1}},
		Reasons: map[int64][]service.RecommendReason{},
	}}
	h := handler.NewEntryHandlerHelper(mockService, nil).WithRecommend(recommend)

	var got service.EntryListParams
	mockService.EXPECT().List(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, params service.EntryListParams) ([]model.Entry, error) {
			got = params
			return []model.Entry{{ID: 7, FeedID: 1}}, nil
		},
	)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries?contentType=recommended&starredOnly=true", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, h.List(c))
	var resp handler.EntryListResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Len(t, resp.Entries, 1)
	require.True(t, got.StarredOnly)
	require.Nil(t, got.ContentType, "推荐视图的 starredOnly 不按 contentType 过滤，按全部星标取数")
	require.Zero(t, recommend.listCalls, "starredOnly 不应误走推荐分支")
}

func TestEntryHandler_Count_RecommendedStarredOnlyUsesPlainStarredCount(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	recommend := &fakeRecommendService{count: 9}
	h := handler.NewEntryHandlerHelper(mockService, nil).WithRecommend(recommend)

	var got service.EntryListParams
	mockService.EXPECT().Count(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, params service.EntryListParams) (int, error) {
			got = params
			return 4, nil
		},
	)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries/count?contentType=recommended&starredOnly=true", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, h.Count(c))
	var resp handler.EntryCountResponse
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, 4, resp.Count)
	require.True(t, got.StarredOnly)
	require.Nil(t, got.ContentType)
	require.Zero(t, recommend.countCalls, "starredOnly 不应误走推荐计数分支")
}

// starredOnly 不能绕过 contentType 非法校验（审查 P2-6 / P3-6）。
func TestEntryHandler_List_StarredOnlyStillRejectsInvalidContentType(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries?contentType=bogus&starredOnly=true", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, h.List(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestEntryHandler_Count_StarredOnlyStillRejectsInvalidContentType(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries/count?contentType=bogus&starredOnly=true", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, h.Count(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

// contentType 前后带空格时，推荐判定与普通分支口径一致（统一 TrimSpace，审查 P3-6）。
func TestEntryHandler_List_RecommendedTrimmedStarredOnlyUsesPlainList(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	recommend := &fakeRecommendService{result: &service.RecommendResult{
		Entries: []model.Entry{{ID: 1, FeedID: 1}},
		Reasons: map[int64][]service.RecommendReason{},
	}}
	h := handler.NewEntryHandlerHelper(mockService, nil).WithRecommend(recommend)

	var got service.EntryListParams
	mockService.EXPECT().List(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, params service.EntryListParams) ([]model.Entry, error) {
			got = params
			return nil, nil
		},
	)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/entries?contentType=%20recommended%20&starredOnly=true", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, h.List(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.True(t, got.StarredOnly)
	require.Nil(t, got.ContentType)
	require.Zero(t, recommend.listCalls)
}
