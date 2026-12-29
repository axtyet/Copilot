package handler_test

import (
	"context"
	"net/http"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"github.com/stretchr/testify/require"

	"krss/backend/internal/handler"
	"krss/backend/internal/service"
)

type fakeSyncSourceService struct {
	service.SyncSourceService
	status          service.SyncSourceStatus
	statusErr       error
	started         bool
	syncErr         error
	policy          service.SyncSourceAddPolicy
	policyErr       error
	counts          map[string]int
	countsErr       error
	convertedFeed   model.Feed
	convertFeedErr  error
	convertAllRes   service.ConvertAllToLocalResult
	convertAllErr   error
	gotConvertID    int64
	gotConvertAllID string
	feedsResult     service.FeedsSyncResult
	feedsErr        error
	feedsCalls      int
}

func (f *fakeSyncSourceService) Status(_ context.Context) (service.SyncSourceStatus, error) {
	return f.status, f.statusErr
}

func (f *fakeSyncSourceService) TriggerSync(_ context.Context) (bool, error) {
	return f.started, f.syncErr
}

func (f *fakeSyncSourceService) SyncFeedsNow(_ context.Context) (service.FeedsSyncResult, error) {
	f.feedsCalls++
	return f.feedsResult, f.feedsErr
}

func (f *fakeSyncSourceService) AddPolicy(_ context.Context) (service.SyncSourceAddPolicy, error) {
	return f.policy, f.policyErr
}

func (f *fakeSyncSourceService) ManagedFeedCounts(_ context.Context) (map[string]int, error) {
	return f.counts, f.countsErr
}

func (f *fakeSyncSourceService) ConvertFeedToLocal(_ context.Context, feedID int64) (model.Feed, error) {
	f.gotConvertID = feedID
	return f.convertedFeed, f.convertFeedErr
}

func (f *fakeSyncSourceService) ConvertAllManagedFeedsToLocal(_ context.Context, pluginID string) (service.ConvertAllToLocalResult, error) {
	f.gotConvertAllID = pluginID
	return f.convertAllRes, f.convertAllErr
}

func TestSyncSourceHandler_Status(t *testing.T) {
	e := newTestEcho()
	svc := &fakeSyncSourceService{status: service.SyncSourceStatus{
		Configured:     true,
		PluginID:       "miniflux",
		ProviderID:     "default",
		Label:          "Miniflux",
		Enabled:        true,
		Syncing:        false,
		LastSyncAt:     "2026-12-28T00:00:00Z",
		LastAttemptAt:  "2026-12-28T00:00:00Z",
		LastError:      "",
		LastWarning:    "",
		PendingChanges: 3,
	}}
	req := newJSONRequest(http.MethodGet, "/api/sync-source/status", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, handler.NewSyncSourceHandler(svc).Status(c))

	var got service.SyncSourceStatus
	assertJSONResponse(t, rec, http.StatusOK, &got)
	require.True(t, got.Configured)
	require.Equal(t, "miniflux", got.PluginID)
	require.Equal(t, "default", got.ProviderID)
	require.Equal(t, "Miniflux", got.Label)
	require.True(t, got.Enabled)
	require.Equal(t, 3, got.PendingChanges)
	require.Equal(t, "2026-12-28T00:00:00Z", got.LastSyncAt)

	// 字段名是前端契约：JSON 必须包含全部字段（缺省值也要序列化出来）。
	require.Contains(t, rec.Body.String(), `"configured":true`)
	require.Contains(t, rec.Body.String(), `"pluginId":"miniflux"`)
	require.Contains(t, rec.Body.String(), `"pendingChanges":3`)
	require.Contains(t, rec.Body.String(), `"lastWarning":""`)
}

func TestSyncSourceHandler_Sync(t *testing.T) {
	h := func(started bool, syncErr error) *handler.SyncSourceHandler {
		return handler.NewSyncSourceHandler(&fakeSyncSourceService{started: started, syncErr: syncErr})
	}

	t.Run("started true", func(t *testing.T) {
		e := newTestEcho()
		req := newJSONRequest(http.MethodPost, "/api/sync-source/sync", nil)
		c, rec := newTestContext(e, req)
		require.NoError(t, h(true, nil).Sync(c))
		var body struct {
			Started bool `json:"started"`
		}
		assertJSONResponse(t, rec, http.StatusOK, &body)
		require.True(t, body.Started)
	})

	t.Run("already syncing started false", func(t *testing.T) {
		e := newTestEcho()
		req := newJSONRequest(http.MethodPost, "/api/sync-source/sync", nil)
		c, rec := newTestContext(e, req)
		require.NoError(t, h(false, nil).Sync(c))
		var body struct {
			Started bool `json:"started"`
		}
		assertJSONResponse(t, rec, http.StatusOK, &body)
		require.False(t, body.Started)
	})

	t.Run("not configured 400", func(t *testing.T) {
		e := newTestEcho()
		req := newJSONRequest(http.MethodPost, "/api/sync-source/sync", nil)
		c, rec := newTestContext(e, req)
		require.NoError(t, h(false, service.ErrSyncSourceNotConfigured).Sync(c))
		var body struct {
			Error string `json:"error"`
		}
		assertJSONResponse(t, rec, http.StatusBadRequest, &body)
		require.NotEmpty(t, body.Error)
	})

	for _, tc := range []struct {
		name string
		err  error
	}{
		{"disabled 409", service.ErrSyncSourceDisabled},
		{"not authorized 409", service.ErrSyncSourceNotAuthorized},
		{"missing capability 409", service.ErrSyncSourceCapabilityMissing},
	} {
		t.Run(tc.name, func(t *testing.T) {
			e := newTestEcho()
			req := newJSONRequest(http.MethodPost, "/api/sync-source/sync", nil)
			c, rec := newTestContext(e, req)
			require.NoError(t, h(false, tc.err).Sync(c))
			require.Equal(t, http.StatusConflict, rec.Code)
			require.Contains(t, rec.Body.String(), "error")
		})
	}
}

func TestSyncSourceHandler_AddPolicy(t *testing.T) {
	e := newTestEcho()
	svc := &fakeSyncSourceService{policy: service.SyncSourceAddPolicy{
		Active:         true,
		PluginID:       "src-a",
		PluginName:     "Source A",
		AllowNested:    false,
		FeedOperations: []string{"create", "update"},
	}}
	req := newJSONRequest(http.MethodGet, "/api/sync-source/add-policy", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, handler.NewSyncSourceHandler(svc).AddPolicy(c))

	var got service.SyncSourceAddPolicy
	assertJSONResponse(t, rec, http.StatusOK, &got)
	require.True(t, got.Active)
	require.Equal(t, "src-a", got.PluginID)
	require.False(t, got.AllowNested)
	require.Equal(t, []string{"create", "update"}, got.FeedOperations)

	// 冲突错误 → 409，code 前缀 sync_source_。
	errSvc := &fakeSyncSourceService{policyErr: &service.SyncSourceError{Code: "conflict", Message: "多个同步源同时开启"}}
	req2 := newJSONRequest(http.MethodGet, "/api/sync-source/add-policy", nil)
	c2, rec2 := newTestContext(e, req2)
	require.NoError(t, handler.NewSyncSourceHandler(errSvc).AddPolicy(c2))
	require.Equal(t, http.StatusConflict, rec2.Code)
	require.Contains(t, rec2.Body.String(), `"code":"sync_source_conflict"`)
	require.Contains(t, rec2.Body.String(), "多个同步源同时开启")
}

func TestSyncSourceHandler_SyncSourceErrorStatusMapping(t *testing.T) {
	cases := []struct {
		code    string
		status  int
		message string
	}{
		{"invalid", http.StatusBadRequest, "参数不合法：标题不能为空"},
		{"not_configured", http.StatusBadRequest, "请先填写同步源服务器地址与 Token"},
		{"unsupported", http.StatusBadRequest, "插件不支持该操作"},
		{"conflict", http.StatusConflict, "订阅地址已存在"},
		{"unauthorized", http.StatusConflict, "未获同步源授权"},
		{"disabled", http.StatusConflict, "同步源插件已停用"},
		{"not_found", http.StatusNotFound, "远端订阅不存在"},
		{"upstream", http.StatusBadGateway, "上游 HTTP 500"},
		{"unknown_code", http.StatusBadGateway, "未知错误兜底 502"},
	}
	for _, tc := range cases {
		t.Run(tc.code, func(t *testing.T) {
			e := newTestEcho()
			svc := &fakeSyncSourceService{policyErr: &service.SyncSourceError{Code: tc.code, Message: tc.message}}
			req := newJSONRequest(http.MethodGet, "/api/sync-source/add-policy", nil)
			c, rec := newTestContext(e, req)
			require.NoError(t, handler.NewSyncSourceHandler(svc).AddPolicy(c))
			require.Equal(t, tc.status, rec.Code)
			// Message 原样透出；Code 带 sync_source_ 前缀。
			require.Contains(t, rec.Body.String(), `"error":"`+tc.message+`"`)
			require.Contains(t, rec.Body.String(), `"code":"sync_source_`+tc.code+`"`)
		})
	}
}

func TestSyncSourceHandler_ManagedCounts(t *testing.T) {
	e := newTestEcho()
	svc := &fakeSyncSourceService{counts: map[string]int{"miniflux": 68, "freshrss": 3}}
	req := newJSONRequest(http.MethodGet, "/api/sync-source/managed-counts", nil)
	c, rec := newTestContext(e, req)
	require.NoError(t, handler.NewSyncSourceHandler(svc).ManagedCounts(c))
	assertJSONResponse(t, rec, http.StatusOK, nil)
	require.Contains(t, rec.Body.String(), `"counts":{"freshrss":3,"miniflux":68}`)

	// nil map 也输出 {}，前端可直接读取。
	nilSvc := &fakeSyncSourceService{}
	req2 := newJSONRequest(http.MethodGet, "/api/sync-source/managed-counts", nil)
	c2, rec2 := newTestContext(e, req2)
	require.NoError(t, handler.NewSyncSourceHandler(nilSvc).ManagedCounts(c2))
	assertJSONResponse(t, rec2, http.StatusOK, nil)
	require.Contains(t, rec2.Body.String(), `"counts":{}`)
}

func TestSyncSourceHandler_ConvertFeedToLocal(t *testing.T) {
	e := newTestEcho()
	svc := &fakeSyncSourceService{convertedFeed: model.Feed{
		ID:         2137353009091317763,
		Title:      "Converted Feed",
		URL:        "https://example.com/feed.xml",
		SourceType: model.FeedSourceRSS,
	}}
	req := newJSONRequest(http.MethodPost, "/api/sync-source/feeds/2137353009091317763/convert-to-local", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "2137353009091317763"})
	require.NoError(t, handler.NewSyncSourceHandler(svc).ConvertFeedToLocal(c))
	require.Equal(t, int64(2137353009091317763), svc.gotConvertID)
	require.Equal(t, http.StatusOK, rec.Code)
	var body struct {
		ID         string `json:"id"`
		Title      string `json:"title"`
		SourceType string `json:"sourceType"`
	}
	parseJSONResponse(t, rec, &body)
	require.Equal(t, "2137353009091317763", body.ID)
	require.Equal(t, "Converted Feed", body.Title)
	require.Equal(t, model.FeedSourceRSS, body.SourceType)

	// 非法 id → 400。
	badReq := newJSONRequest(http.MethodPost, "/api/sync-source/feeds/abc/convert-to-local", nil)
	badC, badRec := newTestContext(e, badReq)
	setPathParams(badC, map[string]string{"id": "abc"})
	require.NoError(t, handler.NewSyncSourceHandler(svc).ConvertFeedToLocal(badC))
	require.Equal(t, http.StatusBadRequest, badRec.Code)

	for _, tc := range []struct {
		name   string
		err    error
		status int
	}{
		{"not found", service.ErrNotFound, http.StatusNotFound},
		{"not managed", service.ErrFeedNotManaged, http.StatusConflict},
		{"other plugin", service.ErrFeedManagedByOtherPlugin, http.StatusConflict},
	} {
		t.Run(tc.name, func(t *testing.T) {
			errSvc := &fakeSyncSourceService{convertFeedErr: tc.err}
			req := newJSONRequest(http.MethodPost, "/api/sync-source/feeds/1/convert-to-local", nil)
			c, rec := newTestContext(e, req)
			setPathParams(c, map[string]string{"id": "1"})
			require.NoError(t, handler.NewSyncSourceHandler(errSvc).ConvertFeedToLocal(c))
			require.Equal(t, tc.status, rec.Code)
			require.Contains(t, rec.Body.String(), `"error"`)
		})
	}
}

func TestSyncSourceHandler_ConvertAllFeedsToLocal(t *testing.T) {
	e := newTestEcho()
	svc := &fakeSyncSourceService{convertAllRes: service.ConvertAllToLocalResult{
		PluginID:  "freshrss",
		Converted: 2,
		FeedIDs:   []int64{2137353009091317763, 2137353009091317764},
	}}
	req := newJSONRequest(http.MethodPost, "/api/sync-source/plugins/freshrss/convert-all-to-local", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"pluginId": "freshrss"})
	require.NoError(t, handler.NewSyncSourceHandler(svc).ConvertAllFeedsToLocal(c))
	require.Equal(t, "freshrss", svc.gotConvertAllID)
	require.Equal(t, http.StatusOK, rec.Code)
	var body struct {
		PluginID  string   `json:"pluginId"`
		Converted int      `json:"converted"`
		FeedIDs   []string `json:"feedIds"`
	}
	parseJSONResponse(t, rec, &body)
	require.Equal(t, "freshrss", body.PluginID)
	require.Equal(t, 2, body.Converted)
	require.Equal(t, []string{"2137353009091317763", "2137353009091317764"}, body.FeedIDs)

	// 批量转换 0 个：feedIds 必须是 []（不是 null）。
	emptySvc := &fakeSyncSourceService{convertAllRes: service.ConvertAllToLocalResult{PluginID: "freshrss"}}
	emptyReq := newJSONRequest(http.MethodPost, "/api/sync-source/plugins/freshrss/convert-all-to-local", nil)
	emptyC, emptyRec := newTestContext(e, emptyReq)
	setPathParams(emptyC, map[string]string{"pluginId": "freshrss"})
	require.NoError(t, handler.NewSyncSourceHandler(emptySvc).ConvertAllFeedsToLocal(emptyC))
	require.Equal(t, http.StatusOK, emptyRec.Code)
	require.Contains(t, emptyRec.Body.String(), `"converted":0`)
	require.Contains(t, emptyRec.Body.String(), `"feedIds":[]`)

	// 空白 pluginId → 400。
	wsReq := newJSONRequest(http.MethodPost, "/api/sync-source/plugins/%20/convert-all-to-local", nil)
	wsC, wsRec := newTestContext(e, wsReq)
	setPathParams(wsC, map[string]string{"pluginId": "   "})
	require.NoError(t, handler.NewSyncSourceHandler(svc).ConvertAllFeedsToLocal(wsC))
	require.Equal(t, http.StatusBadRequest, wsRec.Code)

	// 错误透出：非法插件 → 400。
	errSvc := &fakeSyncSourceService{convertAllErr: service.ErrInvalid}
	errReq := newJSONRequest(http.MethodPost, "/api/sync-source/plugins/x/convert-all-to-local", nil)
	errC, errRec := newTestContext(e, errReq)
	setPathParams(errC, map[string]string{"pluginId": "x"})
	require.NoError(t, handler.NewSyncSourceHandler(errSvc).ConvertAllFeedsToLocal(errC))
	require.Equal(t, http.StatusBadRequest, errRec.Code)
}

func TestSyncSourceHandler_SyncFeeds(t *testing.T) {
	t.Run("ok synced", func(t *testing.T) {
		e := newTestEcho()
		svc := &fakeSyncSourceService{feedsResult: service.FeedsSyncResult{Synced: true, LastFeedsSyncAt: "2026-12-28T12:00:00Z"}}
		req := newJSONRequest(http.MethodPost, "/api/sync-source/sync-feeds", nil)
		c, rec := newTestContext(e, req)
		require.NoError(t, handler.NewSyncSourceHandler(svc).SyncFeeds(c))
		require.Equal(t, 1, svc.feedsCalls)
		var body struct {
			Synced          bool   `json:"synced"`
			LastFeedsSyncAt string `json:"lastFeedsSyncAt"`
			Reason          string `json:"reason"`
		}
		assertJSONResponse(t, rec, http.StatusOK, &body)
		require.True(t, body.Synced)
		require.Equal(t, "2026-12-28T12:00:00Z", body.LastFeedsSyncAt)
		require.Empty(t, body.Reason)
	})

	t.Run("skipped returns 200 with reason", func(t *testing.T) {
		e := newTestEcho()
		svc := &fakeSyncSourceService{feedsResult: service.FeedsSyncResult{Synced: false, LastFeedsSyncAt: "2026-12-28T12:00:00Z", Reason: "cooldown"}}
		req := newJSONRequest(http.MethodPost, "/api/sync-source/sync-feeds", nil)
		c, rec := newTestContext(e, req)
		require.NoError(t, handler.NewSyncSourceHandler(svc).SyncFeeds(c))
		var body struct {
			Synced          bool   `json:"synced"`
			LastFeedsSyncAt string `json:"lastFeedsSyncAt"`
			Reason          string `json:"reason"`
		}
		assertJSONResponse(t, rec, http.StatusOK, &body)
		require.False(t, body.Synced)
		require.Equal(t, "cooldown", body.Reason)
	})

	t.Run("not configured 400", func(t *testing.T) {
		e := newTestEcho()
		svc := &fakeSyncSourceService{feedsErr: service.ErrSyncSourceNotConfigured}
		req := newJSONRequest(http.MethodPost, "/api/sync-source/sync-feeds", nil)
		c, rec := newTestContext(e, req)
		require.NoError(t, handler.NewSyncSourceHandler(svc).SyncFeeds(c))
		require.Equal(t, http.StatusBadRequest, rec.Code)
		require.Contains(t, rec.Body.String(), "error")
	})

	t.Run("disabled 409", func(t *testing.T) {
		e := newTestEcho()
		svc := &fakeSyncSourceService{feedsErr: service.ErrSyncSourceDisabled}
		req := newJSONRequest(http.MethodPost, "/api/sync-source/sync-feeds", nil)
		c, rec := newTestContext(e, req)
		require.NoError(t, handler.NewSyncSourceHandler(svc).SyncFeeds(c))
		require.Equal(t, http.StatusConflict, rec.Code)
		require.Contains(t, rec.Body.String(), "error")
	})
}
