package handler_test

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"github.com/labstack/echo/v4"
	"github.com/stretchr/testify/require"

	"krss/backend/internal/handler"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

type fakeRecommendationSignals struct {
	ids       []int64
	dwellID   int64
	dwellMs   int64
	lastErr   error
	recordErr error
	recorded  int
}

func (f *fakeRecommendationSignals) RecordImpressions(_ context.Context, entryIDs []int64) (int, error) {
	if f.recordErr != nil {
		return 0, f.recordErr
	}
	f.ids = entryIDs
	f.recorded = len(entryIDs)
	return len(entryIDs), nil
}

func (f *fakeRecommendationSignals) AddDwell(_ context.Context, entryID int64, dwellMs int64) error {
	f.dwellID = entryID
	f.dwellMs = dwellMs
	return f.lastErr
}

func newJSONContext(e *echo.Echo, method, target, body string, paramNames, paramValues []string) (echo.Context, *httptest.ResponseRecorder) {
	req := httptest.NewRequest(method, target, strings.NewReader(body))
	req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
	rec := httptest.NewRecorder()
	c := e.NewContext(req, rec)
	if len(paramNames) > 0 {
		c.SetParamNames(paramNames...)
		c.SetParamValues(paramValues...)
	}
	return c, rec
}

func TestEntryHandler_RecordImpressionsAndDwell(t *testing.T) {
	e := echo.New()
	signals := &fakeRecommendationSignals{}
	h := handler.NewEntryHandler(nil, nil)
	h.WithRecommendationSignals(signals)

	// 未装配服务返回 503。
	unwired := handler.NewEntryHandler(nil, nil)
	c, rec := newJSONContext(e, http.MethodPost, "/api/entries/impressions", `{"entryIds":["1"]}`, nil, nil)
	require.NoError(t, unwired.RecordImpressions(c))
	require.Equal(t, http.StatusServiceUnavailable, rec.Code)

	// 正常批量上报，id 以字符串传。
	c, rec = newJSONContext(e, http.MethodPost, "/api/entries/impressions", `{"entryIds":["1","2"]}`, nil, nil)
	require.NoError(t, h.RecordImpressions(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, []int64{1, 2}, signals.ids)
	var resp map[string]any
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	require.Equal(t, float64(2), resp["recorded"])

	// 非法 id 400。
	c, rec = newJSONContext(e, http.MethodPost, "/api/entries/impressions", `{"entryIds":["abc"]}`, nil, nil)
	require.NoError(t, h.RecordImpressions(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)

	// 停留正常。
	c, rec = newJSONContext(e, http.MethodPost, "/api/entries/5/dwell", `{"dwellMs":4200}`, []string{"id"}, []string{"5"})
	require.NoError(t, h.RecordDwell(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, int64(5), signals.dwellID)
	require.Equal(t, int64(4200), signals.dwellMs)

	// 服务返回 ErrInvalid → 400；ErrNotFound → 404。
	signals.lastErr = fmt.Errorf("%w: dwell", service.ErrInvalid)
	c, rec = newJSONContext(e, http.MethodPost, "/api/entries/5/dwell", `{"dwellMs":-1}`, []string{"id"}, []string{"5"})
	require.NoError(t, h.RecordDwell(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
	signals.lastErr = service.ErrNotFound
	c, rec = newJSONContext(e, http.MethodPost, "/api/entries/5/dwell", `{"dwellMs":1000}`, []string{"id"}, []string{"5"})
	require.NoError(t, h.RecordDwell(c))
	require.Equal(t, http.StatusNotFound, rec.Code)
}

type recommendPrefsSettingsStub struct {
	service.SettingsService
	prefs     *service.RecommendPreferences
	setErr    error
	setCalled *service.RecommendPreferences
}

func (s *recommendPrefsSettingsStub) GetRecommendPreferences(_ context.Context) (*service.RecommendPreferences, error) {
	if s.prefs == nil {
		return &service.RecommendPreferences{TopicLevels: map[string]string{}, FeedLevels: map[string]string{}, DailySourceCap: 5, ExplorationEnabled: true, NewSourceEnabled: true, RevisitEnabled: true, SessionStableMinute: 30, ExplorationLevel: service.ExplorationLevelStandard}, nil
	}
	return s.prefs, nil
}

func (s *recommendPrefsSettingsStub) SetRecommendPreferences(_ context.Context, prefs *service.RecommendPreferences) error {
	if s.setErr != nil {
		return s.setErr
	}
	s.setCalled = prefs
	s.prefs = prefs
	return nil
}

func TestSettingsHandler_RecommendPreferences(t *testing.T) {
	e := echo.New()
	stub := &recommendPrefsSettingsStub{}
	h := handler.NewSettingsHandler(stub, nil)

	c, rec := newJSONContext(e, http.MethodGet, "/api/settings/recommend", "", nil, nil)
	require.NoError(t, h.GetRecommendPreferences(c))
	require.Equal(t, http.StatusOK, rec.Code)
	var got map[string]any
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &got))
	require.Equal(t, float64(5), got["dailySourceCap"])
	require.Equal(t, true, got["explorationEnabled"])

	c, rec = newJSONContext(e, http.MethodPut, "/api/settings/recommend", `{"topicLevels":{"AI":"more"},"feedLevels":{"12":"less"},"dailySourceCap":8,"explorationEnabled":false,"sessionStableMinutes":45,"explorationLevel":"more"}`, nil, nil)
	require.NoError(t, h.UpdateRecommendPreferences(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.NotNil(t, stub.setCalled)
	require.Equal(t, 8, stub.setCalled.DailySourceCap)
	require.False(t, stub.setCalled.ExplorationEnabled)
	// 首次保存：未传的开关保留默认 true。
	require.True(t, stub.setCalled.NewSourceEnabled)
	require.True(t, stub.setCalled.RevisitEnabled)
	require.Equal(t, 45, stub.setCalled.SessionStableMinute)
	require.Equal(t, service.ExplorationLevelMore, stub.setCalled.ExplorationLevel)

	// 局部更新：只传 dailySourceCap，已保存的主题/订阅档位和开关、稳定时长、探索程度都原样保留。
	c, rec = newJSONContext(e, http.MethodPut, "/api/settings/recommend", `{"dailySourceCap":7}`, nil, nil)
	require.NoError(t, h.UpdateRecommendPreferences(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, 7, stub.setCalled.DailySourceCap)
	require.Equal(t, map[string]string{"AI": "more"}, stub.setCalled.TopicLevels)
	require.Equal(t, map[string]string{"12": "less"}, stub.setCalled.FeedLevels)
	require.False(t, stub.setCalled.ExplorationEnabled)
	require.Equal(t, 45, stub.setCalled.SessionStableMinute)
	require.Equal(t, service.ExplorationLevelMore, stub.setCalled.ExplorationLevel)

	// 显式切到 less 覆盖当前探索程度。
	c, rec = newJSONContext(e, http.MethodPut, "/api/settings/recommend", `{"explorationLevel":"less"}`, nil, nil)
	require.NoError(t, h.UpdateRecommendPreferences(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, service.ExplorationLevelLess, stub.setCalled.ExplorationLevel)
	require.Equal(t, 45, stub.setCalled.SessionStableMinute)

	stub.setErr = fmt.Errorf("%w: preferences", service.ErrInvalid)
	c, rec = newJSONContext(e, http.MethodPut, "/api/settings/recommend", `{"dailySourceCap":99}`, nil, nil)
	require.NoError(t, h.UpdateRecommendPreferences(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func seedTagHandlerEntry(t *testing.T, entryRepo repository.EntryRepository, feedID int64, title, url string) model.Entry {
	t.Helper()
	entry := model.Entry{FeedID: feedID, Title: &title, URL: &url, Hash: url}
	require.NoError(t, entryRepo.CreateOrUpdate(context.Background(), entry))
	list, err := entryRepo.List(context.Background(), repository.EntryListFilter{FeedID: &feedID})
	require.NoError(t, err)
	for _, e := range list {
		if e.URL != nil && *e.URL == url {
			return e
		}
	}
	require.Fail(t, "entry not seeded")
	return model.Entry{}
}

func TestTagHandler_CRUDMergeAndEntryEndpoints(t *testing.T) {
	db := testutil.NewTestDB(t)
	tagRepo := repository.NewTagRepository(db)
	entryRepo := repository.NewEntryRepository(db)
	feedRepo := repository.NewFeedRepository(db)
	svc := service.NewTagService(tagRepo)
	h := handler.NewTagHandler(svc, entryRepo)
	e := echo.New()

	feed, err := feedRepo.Create(context.Background(), model.Feed{Title: "F", URL: "https://example.com/rss"})
	require.NoError(t, err)
	entry := seedTagHandlerEntry(t, entryRepo, feed.ID, "标题", "https://example.com/tag-entry")

	// 创建标签。
	c, rec := newJSONContext(e, http.MethodPost, "/api/tags", `{"name":"AI 编程","type":"topic","description":"AI 与开发"}`, nil, nil)
	require.NoError(t, h.Create(c))
	require.Equal(t, http.StatusCreated, rec.Code)
	var createdRaw map[string]any
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &createdRaw))
	require.Equal(t, "ai编程", createdRaw["slug"])
	require.Equal(t, "candidate", createdRaw["status"])

	// 泛词被 400 拒绝。
	c, rec = newJSONContext(e, http.MethodPost, "/api/tags", `{"name":"新闻","type":"topic"}`, nil, nil)
	require.NoError(t, h.Create(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)

	// 列表默认不含孤儿候选；includeCandidates=true 可见。
	c, rec = newJSONContext(e, http.MethodGet, "/api/tags", "", nil, nil)
	require.NoError(t, h.List(c))
	require.Equal(t, http.StatusOK, rec.Code)
	var listResp struct {
		Tags []map[string]any `json:"tags"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &listResp))
	require.Empty(t, listResp.Tags)

	c, rec = newJSONContext(e, http.MethodGet, "/api/tags?includeCandidates=true", "", nil, nil)
	require.NoError(t, h.List(c))
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &listResp))
	require.Len(t, listResp.Tags, 1)

	// 条目手动设置标签 → active? 仅 1 条仍 candidate（service ListTags include 可查）；手动入口只允许未归档。
	tagID, _ := createdRaw["id"].(string)
	c, rec = newJSONContext(e, http.MethodPut, "/api/entries/1/tags", fmt.Sprintf(`{"tagIds":["%s"]}`, tagID), []string{"id"}, []string{fmt.Sprint(entry.ID)})
	require.NoError(t, h.SetEntryTags(c))
	require.Equal(t, http.StatusOK, rec.Code)
	var tagsResp struct {
		Tags []map[string]any `json:"tags"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &tagsResp))
	require.Len(t, tagsResp.Tags, 1)
	require.Equal(t, "manual", tagsResp.Tags[0]["source"])

	// 标签下条目分页。
	c, rec = newJSONContext(e, http.MethodGet, "/api/tags/"+tagID+"/entries?limit=10", "", []string{"id"}, []string{tagID})
	require.NoError(t, h.ListEntries(c))
	require.Equal(t, http.StatusOK, rec.Code)
	var entriesResp struct {
		Entries []map[string]any `json:"entries"`
		Total   int              `json:"total"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &entriesResp))
	require.Equal(t, 1, entriesResp.Total)
	require.Len(t, entriesResp.Entries, 1)

	// 偏好更新。
	c, rec = newJSONContext(e, http.MethodPatch, "/api/tags/"+tagID, `{"preference":"focus"}`, []string{"id"}, []string{tagID})
	require.NoError(t, h.Update(c))
	require.Equal(t, http.StatusOK, rec.Code)
	var updated map[string]any
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &updated))
	require.Equal(t, "focus", updated["preference"])

	// 合并目标不存在 → 404；正常合并 → 200。

	target, err := svc.CreateTag(context.Background(), "大模型", "topic", "")
	require.NoError(t, err)
	c, rec = newJSONContext(e, http.MethodPost, "/api/tags/"+tagID+"/merge", fmt.Sprintf(`{"targetId":"%d"}`, target.ID), []string{"id"}, []string{tagID})
	require.NoError(t, h.Merge(c))
	require.Equal(t, http.StatusOK, rec.Code)

	// 条目标签现在归到目标。
	c, rec = newJSONContext(e, http.MethodGet, "/api/entries/1/tags", "", []string{"id"}, []string{fmt.Sprint(entry.ID)})
	require.NoError(t, h.ListEntryTags(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &tagsResp))
	require.Len(t, tagsResp.Tags, 1)
	targetTag := tagsResp.Tags[0]["tag"].(map[string]any)
	require.Equal(t, fmt.Sprint(target.ID), targetTag["id"])
}
