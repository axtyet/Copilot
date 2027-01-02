package handler_test

import (
	"context"
	"encoding/json"
	"net/http"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"krss/backend/internal/handler"
	"krss/backend/internal/repository"
	"krss/backend/internal/service"
	"krss/backend/internal/service/mock"
)

type fakeConstraintsService struct {
	items       []service.ConstraintView
	created     service.ConstraintView
	revokedID   int64
	opts        *service.FeedbackOptions
	createInput struct{ dimension, value, label string }
}

func (f *fakeConstraintsService) List(context.Context) ([]service.ConstraintView, error) {
	return f.items, nil
}

func (f *fakeConstraintsService) Create(_ context.Context, dimension, value, label string) (service.ConstraintView, error) {
	f.createInput = struct{ dimension, value, label string }{dimension, value, label}
	return f.created, nil
}

func (f *fakeConstraintsService) Revoke(_ context.Context, id int64) error {
	f.revokedID = id
	return nil
}

func (f *fakeConstraintsService) FeedbackOptions(context.Context, int64) (*service.FeedbackOptions, error) {
	return f.opts, nil
}

type fakeMemoryService struct {
	status service.ExternalMemoryStatus
}

func (f *fakeMemoryService) Recall(context.Context) service.ExternalMemorySnapshot {
	return service.ExternalMemorySnapshot{}
}

func (f *fakeMemoryService) Peek(context.Context) service.ExternalMemorySnapshot {
	return service.ExternalMemorySnapshot{}
}

func (f *fakeMemoryService) Refresh(context.Context) service.ExternalMemorySnapshot {
	return service.ExternalMemorySnapshot{}
}

func (f *fakeMemoryService) BonusFor(model.Entry, []repository.EntryTag, service.ExternalMemorySnapshot) service.ExternalMemoryHit {
	return service.ExternalMemoryHit{}
}

func (f *fakeMemoryService) Status(context.Context) service.ExternalMemoryStatus {
	return f.status
}

type fakeProviderService struct {
	clearedKind string
}

func (f *fakeProviderService) Providers(context.Context, string) ([]service.ProviderInfo, error) {
	return nil, nil
}

func (f *fakeProviderService) SelectProvider(context.Context, string, string, string) error {
	return nil
}

func (f *fakeProviderService) SelectedProvider(context.Context, string) (*plugin.ProviderRef, error) {
	return nil, nil
}

func (f *fakeProviderService) ClearProviderByKind(_ context.Context, kind string) error {
	f.clearedKind = kind
	return nil
}

func TestEntryHandler_MarkMoreLike(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockService := mock.NewMockEntryService(ctrl)
	h := handler.NewEntryHandlerHelper(mockService, nil)

	e := newTestEcho()
	c, rec := newTestContext(e, newJSONRequest(http.MethodPost, "/entries/123/more-like", map[string]bool{"value": true}))
	setPathParams(c, map[string]string{"id": "123"})
	mockService.EXPECT().MarkMoreLike(gomock.Any(), int64(123), true).Return(true, nil)
	require.NoError(t, h.MarkMoreLike(c))
	var resp map[string]any
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "123", resp["entryId"])
	require.Equal(t, true, resp["moreLike"])

	c2, rec2 := newTestContext(e, newJSONRequest(http.MethodPost, "/entries/123/more-like", map[string]bool{"value": false}))
	setPathParams(c2, map[string]string{"id": "123"})
	mockService.EXPECT().MarkMoreLike(gomock.Any(), int64(123), false).Return(false, nil)
	require.NoError(t, h.MarkMoreLike(c2))
	var resp2 map[string]any
	assertJSONResponse(t, rec2, http.StatusOK, &resp2)
	require.Equal(t, false, resp2["moreLike"])
}

func TestRecommendInsightHandler_ConstraintsAndOptions(t *testing.T) {
	e := newTestEcho()
	constraints := &fakeConstraintsService{
		items:   []service.ConstraintView{{ID: 1, Dimension: "tag", Value: "100", Label: "人工智能", CreatedAt: "2026-12-31T00:00:00Z", ExpiresAt: "2027-01-30T00:00:00Z"}},
		created: service.ConstraintView{ID: 2, Dimension: "feed", Value: "5", Label: "订阅标题", CreatedAt: "2026-12-31T00:00:00Z", ExpiresAt: "2027-01-30T00:00:00Z"},
		opts: &service.FeedbackOptions{
			EntryID: "123",
			Feed:    &service.FeedOption{ID: "5", Title: "订阅标题"},
			Author:  &service.AuthorOption{Key: "alice", Label: "Alice"},
			Tags:    []service.TagOption{{ID: "100", Name: "人工智能", Slug: "ai"}},
		},
	}
	h := handler.NewRecommendInsightHandler(nil, constraints, &fakeMemoryService{}, &fakeProviderService{})

	// 列表返回 {items:[...]}
	c, rec := newTestContext(e, newJSONRequest(http.MethodGet, "/recommend/constraints", nil))
	require.NoError(t, h.ListConstraints(c))
	var listResp struct {
		Items []service.ConstraintView `json:"items"`
	}
	assertJSONResponse(t, rec, http.StatusOK, &listResp)
	require.Len(t, listResp.Items, 1)
	require.Equal(t, "人工智能", listResp.Items[0].Label)

	// 创建：透传 dimension/value/label，返回约束 JSON。
	c, rec = newTestContext(e, newJSONRequest(http.MethodPost, "/recommend/constraints", map[string]string{"dimension": "feed", "value": "5"}))
	require.NoError(t, h.CreateConstraint(c))
	var created service.ConstraintView
	assertJSONResponse(t, rec, http.StatusOK, &created)
	require.Equal(t, "feed", constraints.createInput.dimension)
	require.Equal(t, "2", intToString(created.ID))

	// 撤销：解析路径 id，返回 {revoked:true}。
	c, rec = newTestContext(e, newJSONRequest(http.MethodDelete, "/recommend/constraints/2", nil))
	setPathParams(c, map[string]string{"id": "2"})
	require.NoError(t, h.RevokeConstraint(c))
	var revoked map[string]any
	assertJSONResponse(t, rec, http.StatusOK, &revoked)
	require.Equal(t, true, revoked["revoked"])
	require.Equal(t, int64(2), constraints.revokedID)

	// 调整弹窗选项：entryId 路径参数、字段形状。
	c, rec = newTestContext(e, newJSONRequest(http.MethodGet, "/recommend/entries/123/feedback-options", nil))
	setPathParams(c, map[string]string{"entryId": "123"})
	require.NoError(t, h.FeedbackOptions(c))
	var opts service.FeedbackOptions
	assertJSONResponse(t, rec, http.StatusOK, &opts)
	require.Equal(t, "123", opts.EntryID)
	require.Equal(t, "订阅标题", opts.Feed.Title)
	require.Len(t, opts.Tags, 1)
	require.Equal(t, "人工智能", opts.Tags[0].Name)
}

func TestRecommendInsightHandler_DiagnoseAndMemoryStatus(t *testing.T) {
	e := newTestEcho()
	recSvc := &fakeRecommendService{diag: &service.RecommendDiagnosis{
		EntryID:     "2137348354592477184",
		EntryTitle:  "标题",
		EntryTags:   []string{"人工智能"},
		Recommended: true,
		Position:    3,
		Score:       0.66,
		ConstraintHits: []service.ConstraintHit{
			{Dimension: "tag", Value: "100", Label: "人工智能"},
		},
		ConstraintMult: 0.5,
	}}
	mem := &fakeMemoryService{status: service.ExternalMemoryStatus{Configured: false, Provider: nil, ItemCount: 0}}
	providers := &fakeProviderService{}
	h := handler.NewRecommendInsightHandler(recSvc, &fakeConstraintsService{}, mem, providers)

	c, rec := newTestContext(e, newJSONRequest(http.MethodGet, "/recommend/diagnose?entryId=2137348354592477184", nil))
	require.NoError(t, h.DiagnoseEntry(c))
	var raw map[string]any
	assertJSONResponse(t, rec, http.StatusOK, &raw)
	require.IsType(t, "string", raw["entryId"], "entryId 必须序列化为 JSON 字符串，避免 JS 精度丢失")
	require.Equal(t, "2137348354592477184", raw["entryId"])
	require.Equal(t, true, raw["recommended"])
	require.NotNil(t, raw["constraintHits"])
	require.NotNil(t, raw["constraintMultiplier"])

	c, rec = newTestContext(e, newJSONRequest(http.MethodGet, "/recommend/memory/status", nil))
	require.NoError(t, h.MemoryStatus(c))
	var status map[string]any
	assertJSONResponse(t, rec, http.StatusOK, &status)
	providerVal, hasProvider := status["provider"]
	require.True(t, hasProvider, "未配置时也应输出 provider 字段")
	require.Nil(t, providerVal)

	c, rec = newTestContext(e, newJSONRequest(http.MethodDelete, "/plugins/providers/memory", nil))
	setPathParams(c, map[string]string{"kind": "memory"})
	require.NoError(t, h.ClearProvider(c))
	var cleared map[string]any
	assertJSONResponse(t, rec, http.StatusOK, &cleared)
	require.Equal(t, true, cleared["cleared"])
	require.Equal(t, "memory", providers.clearedKind)
}

func intToString(v int64) string {
	b, _ := json.Marshal(v)
	return string(b)
}
