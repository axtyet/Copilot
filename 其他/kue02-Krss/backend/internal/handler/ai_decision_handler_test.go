package handler_test

import (
	"context"
	"errors"
	"net/http"
	"testing"
	"time"

	"krss/backend/internal/handler"
	"github.com/kue02/krss/sdk/model"
	repomock "krss/backend/internal/repository/mock"
	"krss/backend/internal/service"
	svcmock "krss/backend/internal/service/mock"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"
)

// fakeDecisionScorer 是 service.ReadingDecisionScorer 的黑盒替身。
type fakeDecisionScorer struct {
	queued int
	limit  int
}

func (f *fakeDecisionScorer) ScoreNewEntriesAsync(context.Context, model.Feed, []model.Entry) {}
func (f *fakeDecisionScorer) RescoreAsync(_ context.Context, limit int) int {
	f.limit = limit
	return f.queued
}

// fakeProfileLearner 是 service.ProfileLearner 的黑盒替身。
type fakeProfileLearner struct {
	result    *service.LearnProfileResult
	err       error
	called    bool
	calledNow bool
	triggered int
	done      chan struct{}
}

func (f *fakeProfileLearner) LearnReadingProfile(context.Context) (*service.LearnProfileResult, error) {
	f.called = true
	if f.done != nil {
		close(f.done)
	}
	return f.result, f.err
}

func (f *fakeProfileLearner) LearnReadingProfileNow(context.Context) (*service.LearnProfileResult, error) {
	f.calledNow = true
	return f.result, f.err
}

func (f *fakeProfileLearner) TriggerLearnIfNeeded(context.Context) { f.triggered++ }

// TestAIDecisionHandler_LearnProfile 归纳成功返回 learned/计数。
func TestAIDecisionHandler_LearnProfile(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockSettings := svcmock.NewMockSettingsService(ctrl)
	mockRepo := repomock.NewMockEntryAIDecisionRepository(ctrl)
	learner := &fakeProfileLearner{result: &service.LearnProfileResult{
		Learned: "喜欢编程", LearnedAt: "2026-12-23T01:00:00Z", Positive: 3, Negative: 1,
	}}
	h := handler.NewAIDecisionHandler(mockSettings, mockRepo, &fakeDecisionScorer{}).SetProfileLearner(learner)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/reading-profile/learn", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, h.LearnProfile(c))
	require.True(t, learner.calledNow, "手动 learn 走强制归纳路径")
	var resp learnProfileResponseJSON
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "喜欢编程", resp.Learned)
	require.Equal(t, 3, resp.Positive)
	require.Equal(t, 1, resp.Negative)
}

// TestAIDecisionHandler_LearnProfile_Failure 模型失败 → 500，旧值不动（由 service 层保证）。
func TestAIDecisionHandler_LearnProfile_Failure(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockSettings := svcmock.NewMockSettingsService(ctrl)
	mockRepo := repomock.NewMockEntryAIDecisionRepository(ctrl)
	learner := &fakeProfileLearner{err: errors.New("model down")}
	h := handler.NewAIDecisionHandler(mockSettings, mockRepo, &fakeDecisionScorer{}).SetProfileLearner(learner)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/reading-profile/learn", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, h.LearnProfile(c))
	require.Equal(t, http.StatusInternalServerError, rec.Code)
}

// TestAIDecisionHandler_ClearLearned 清空 learned 段。
func TestAIDecisionHandler_ClearLearned(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockSettings := svcmock.NewMockSettingsService(ctrl)
	mockRepo := repomock.NewMockEntryAIDecisionRepository(ctrl)
	h := handler.NewAIDecisionHandler(mockSettings, mockRepo, &fakeDecisionScorer{})

	mockSettings.EXPECT().ClearReadingProfileLearned(gomock.Any()).Return(nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodDelete, "/ai/reading-profile/learned", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, h.ClearLearned(c))
	var resp clearLearnedResponseJSON
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Empty(t, resp.Learned)
	require.Empty(t, resp.LearnedAt)
}

// TestAIDecisionHandler_RescoreCallsLearner 入队前 best-effort 调一次归纳，失败不阻塞重判。
func TestAIDecisionHandler_RescoreCallsLearner(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockSettings := svcmock.NewMockSettingsService(ctrl)
	mockRepo := repomock.NewMockEntryAIDecisionRepository(ctrl)
	learner := &fakeProfileLearner{err: errors.New("best-effort failed"), done: make(chan struct{})}
	scorer := &fakeDecisionScorer{queued: 4}
	h := handler.NewAIDecisionHandler(mockSettings, mockRepo, scorer).SetProfileLearner(learner)

	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/decision/rescore", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, h.Rescore(c))
	select {
	case <-learner.done:
	case <-time.After(2 * time.Second):
		require.Fail(t, "后台归纳未被触发")
	}
	require.True(t, learner.called)
	require.Equal(t, 4, scorer.queued, "归纳失败不阻塞重判")
	var resp decisionRescoreResponseJSON
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, 4, resp.Queued)
}

// TestAIDecisionHandler_GetProfile 读画像：无记录时空串，有记录原样返回。
func TestAIDecisionHandler_GetProfile(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockSettings := svcmock.NewMockSettingsService(ctrl)
	mockRepo := repomock.NewMockEntryAIDecisionRepository(ctrl)
	scorer := &fakeDecisionScorer{queued: 3}
	h := handler.NewAIDecisionHandler(mockSettings, mockRepo, scorer)

	mockSettings.EXPECT().GetReadingProfile(gomock.Any()).Return(
		&service.ReadingProfile{Learned: "想看：\n- 喜欢深度长文\n不想看：\n- 广告", LearnedAt: "2026-12-23T01:00:00Z"}, nil)

	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/ai/reading-profile", nil)
	c, rec := newTestContext(e, req)

	require.NoError(t, h.GetProfile(c))
	var resp readingProfileResponseJSON
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, "想看：\n- 喜欢深度长文\n不想看：\n- 广告", resp.Learned)
	require.Equal(t, "2026-12-23T01:00:00Z", resp.LearnedAt)
}

// TestAIDecisionHandler_GetLabels 只读标签：未判定不返回；entryIds 缺失/非法 400。
func TestAIDecisionHandler_GetLabels(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockSettings := svcmock.NewMockSettingsService(ctrl)
	mockRepo := repomock.NewMockEntryAIDecisionRepository(ctrl)
	h := handler.NewAIDecisionHandler(mockSettings, mockRepo, &fakeDecisionScorer{})

	e := newTestEcho()

	// 缺失 entryIds → 400。
	req := newJSONRequest(http.MethodGet, "/ai/decision/labels", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, h.GetLabels(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)

	// 纯非法值 → 400。
	req = newJSONRequest(http.MethodGet, "/ai/decision/labels?entryIds=abc", nil)
	c, rec = newTestContext(e, req)
	require.NoError(t, h.GetLabels(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)

	// 1、2 都传入；只有 1 已判定。
	mockRepo.EXPECT().GetByEntryIDs(gomock.Any(), []int64{1, 2}).Return(
		map[int64]model.EntryAIDecision{
			1: {EntryID: 1, Want: 0.75, SkipProb: 0.05, Confidence: 0.9},
		}, nil)
	req = newJSONRequest(http.MethodGet, "/ai/decision/labels?entryIds=1,2", nil)
	c, rec = newTestContext(e, req)
	require.NoError(t, h.GetLabels(c))
	var resp decisionLabelsResponseJSON
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Len(t, resp.Items, 1)
	require.Equal(t, "1", resp.Items[0].EntryID)
	require.InDelta(t, 0.75, resp.Items[0].Want, 1e-9)
	require.InDelta(t, 0.05, resp.Items[0].SkipProb, 1e-9)
	require.InDelta(t, 0.9, resp.Items[0].Confidence, 1e-9)
}

// TestAIDecisionHandler_Rescore 后台重判：默认 200、正数 limit 透传、负数 400。
func TestAIDecisionHandler_Rescore(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockSettings := svcmock.NewMockSettingsService(ctrl)
	mockRepo := repomock.NewMockEntryAIDecisionRepository(ctrl)

	// 指定 limit。
	scorer := &fakeDecisionScorer{queued: 7}
	h := handler.NewAIDecisionHandler(mockSettings, mockRepo, scorer)
	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/ai/decision/rescore", map[string]int{"limit": 100})
	c, rec := newTestContext(e, req)
	require.NoError(t, h.Rescore(c))
	var resp decisionRescoreResponseJSON
	assertJSONResponse(t, rec, http.StatusOK, &resp)
	require.Equal(t, 7, resp.Queued)
	require.Equal(t, 100, scorer.limit)

	// 空 body → 默认 200。
	scorer2 := &fakeDecisionScorer{queued: 0}
	h2 := handler.NewAIDecisionHandler(mockSettings, mockRepo, scorer2)
	req = newJSONRequest(http.MethodPost, "/ai/decision/rescore", nil)
	c, _ = newTestContext(e, req)
	require.NoError(t, h2.Rescore(c))
	require.Equal(t, 200, scorer2.limit)

	// 负数 → 400。
	req = newJSONRequest(http.MethodPost, "/ai/decision/rescore", map[string]int{"limit": -5})
	c, rec = newTestContext(e, req)
	require.NoError(t, h2.Rescore(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

type readingProfileResponseJSON struct {
	Learned   string `json:"learned"`
	LearnedAt string `json:"learnedAt"`
}

type decisionLabelItemJSON struct {
	EntryID    string  `json:"entryId"`
	Want       float64 `json:"want"`
	SkipProb   float64 `json:"skipProb"`
	Confidence float64 `json:"confidence"`
}

type decisionLabelsResponseJSON struct {
	Items []decisionLabelItemJSON `json:"items"`
}

type decisionRescoreResponseJSON struct {
	Queued int `json:"queued"`
}

type learnProfileResponseJSON struct {
	Learned   string `json:"learned"`
	LearnedAt string `json:"learnedAt"`
	Positive  int    `json:"positive"`
	Negative  int    `json:"negative"`
}

type clearLearnedResponseJSON struct {
	Learned   string `json:"learned"`
	LearnedAt string `json:"learnedAt"`
}
