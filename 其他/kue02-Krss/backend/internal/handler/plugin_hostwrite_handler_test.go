package handler_test

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/labstack/echo/v4"
	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/handler"
	"krss/backend/internal/service"
)

// fakeHostWriteAPI 嵌入 PluginService（仅类型满足），只覆盖宿主写 / 凭证接口。
type fakeHostWriteAPI struct {
	service.PluginService
	err error

	gotFeedID, gotFolderID, gotFilterID, gotEntryID string
	gotFeed                                         plugin.HostFeedInput
	gotFeedUpdate                                   plugin.HostFeedUpdate
	gotFolder                                       plugin.HostFolderInput
	gotFolderUpdate                                 plugin.HostFolderUpdate
	gotFilter                                       plugin.HostFilterInput
	gotToggle                                       bool
	gotRevert                                       bool
	gotCredentialsSite                              string
	gotCredentialsValues                            map[string]string
	credentials                                     map[string]string
	gotState                                        plugin.HostEntryStateUpdate
	gotMarkAll                                      plugin.HostMarkAllReadRequest
	stateResult                                     plugin.HostEntryStateResult
	gotImpressionIDs                                []string
	gotDwellEntryID                                 string
	gotDwellMs                                      int64
	impressionsRecorded                             int
}

func (f *fakeHostWriteAPI) PluginHostEntrySetRead(_ context.Context, _, entryID string, read bool) error {
	f.gotEntryID = entryID
	return f.err
}
func (f *fakeHostWriteAPI) PluginHostEntrySetStarred(_ context.Context, _, entryID string, starred bool) error {
	f.gotEntryID = entryID
	return f.err
}
func (f *fakeHostWriteAPI) PluginHostUpdateEntriesState(_ context.Context, _ string, in plugin.HostEntryStateUpdate) (plugin.HostEntryStateResult, error) {
	f.gotState = in
	return f.stateResult, f.err
}
func (f *fakeHostWriteAPI) PluginHostMarkAllRead(_ context.Context, _ string, in plugin.HostMarkAllReadRequest) error {
	f.gotMarkAll = in
	return f.err
}
func (f *fakeHostWriteAPI) PluginHostRecordImpressions(_ context.Context, _ string, ids []string) (int, error) {
	f.gotImpressionIDs = ids
	return f.impressionsRecorded, f.err
}
func (f *fakeHostWriteAPI) PluginHostRecordDwell(_ context.Context, _, entryID string, dwellMs int64) error {
	f.gotDwellEntryID, f.gotDwellMs = entryID, dwellMs
	return f.err
}
func (f *fakeHostWriteAPI) PluginHostCreateFeed(_ context.Context, _ string, in plugin.HostFeedInput) (plugin.HostFeed, error) {
	f.gotFeed = in
	return plugin.HostFeed{ID: "101", Title: in.Title}, f.err
}
func (f *fakeHostWriteAPI) PluginHostUpdateFeed(_ context.Context, _, id string, in plugin.HostFeedUpdate) error {
	f.gotFeedID, f.gotFeedUpdate = id, in
	return f.err
}
func (f *fakeHostWriteAPI) PluginHostMoveFeed(_ context.Context, _, id, folderID string) error {
	f.gotFeedID = id
	return f.err
}
func (f *fakeHostWriteAPI) PluginHostDeleteFeed(_ context.Context, _, id string) error {
	f.gotFeedID = id
	return f.err
}
func (f *fakeHostWriteAPI) PluginHostCreateFolder(_ context.Context, _ string, in plugin.HostFolderInput) (plugin.HostFolder, error) {
	f.gotFolder = in
	return plugin.HostFolder{ID: "21", Name: in.Name}, f.err
}
func (f *fakeHostWriteAPI) PluginHostUpdateFolder(_ context.Context, _, id string, in plugin.HostFolderUpdate) error {
	f.gotFolderID, f.gotFolderUpdate = id, in
	return f.err
}
func (f *fakeHostWriteAPI) PluginHostMoveFolder(_ context.Context, _, id, parentID string) error {
	f.gotFolderID = id
	return f.err
}
func (f *fakeHostWriteAPI) PluginHostDeleteFolder(_ context.Context, _, id string) error {
	f.gotFolderID = id
	return f.err
}
func (f *fakeHostWriteAPI) PluginHostCreateFilter(_ context.Context, _ string, in plugin.HostFilterInput) (plugin.HostFilter, error) {
	f.gotFilter = in
	return plugin.HostFilter{ID: "31", Name: in.Name}, f.err
}
func (f *fakeHostWriteAPI) PluginHostUpdateFilter(_ context.Context, _, id string, in plugin.HostFilterInput) error {
	f.gotFilterID, f.gotFilter = id, in
	return f.err
}
func (f *fakeHostWriteAPI) PluginHostToggleFilter(_ context.Context, _, id string, enabled bool) error {
	f.gotFilterID, f.gotToggle = id, enabled
	return f.err
}
func (f *fakeHostWriteAPI) PluginHostDeleteFilter(_ context.Context, _, id string, revert bool) error {
	f.gotFilterID, f.gotRevert = id, revert
	return f.err
}
func (f *fakeHostWriteAPI) PluginHostCredentials(_ context.Context, _, site string) (map[string]string, error) {
	f.gotCredentialsSite = site
	return f.credentials, f.err
}
func (f *fakeHostWriteAPI) PluginHostSaveCredentials(_ context.Context, _, site string, values map[string]string) error {
	f.gotCredentialsSite, f.gotCredentialsValues = site, values
	return f.err
}
func (f *fakeHostWriteAPI) PluginHostCredentialsForAccount(_ context.Context, _, _, accountID string) (map[string]string, error) {
	return f.credentials, f.err
}
func (f *fakeHostWriteAPI) PluginHostCredentialAccounts(_ context.Context, _, _ string) ([]plugin.HostCredentialAccount, error) {
	return []plugin.HostCredentialAccount{}, f.err
}
func (f *fakeHostWriteAPI) PluginHostRSSHub(_ context.Context, _ string) (plugin.RSSHubConfig, error) {
	return plugin.RSSHubConfig{BaseURL: "https://rsshub.app"}, f.err
}

func newHostWriteHTTP(fake *fakeHostWriteAPI) *echo.Echo {
	e := echo.New()
	handler.NewPluginHandler(fake).RegisterRoutes(e.Group("/api"))
	return e
}

func jsonRequest(method, target, body string) *http.Request {
	req := httptest.NewRequest(method, target, strings.NewReader(body))
	if body != "" {
		req.Header.Set("Content-Type", "application/json")
	}
	return req
}

func TestPluginHostWriteHandler_SuccessRoundTrip(t *testing.T) {
	fake := &fakeHostWriteAPI{credentials: map[string]string{"token": "abc"}}
	e := newHostWriteHTTP(fake)

	// 条目已读 / 星标。
	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodPost, "/api/plugins/p/host/entries/7/read", `{"read":false}`))
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.Equal(t, "7", fake.gotEntryID)

	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodPost, "/api/plugins/p/host/entries/8/starred", `{"starred":true}`))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, "8", fake.gotEntryID)

	// 批量状态修改 / 全部标为已读。
	fake.stateResult = plugin.HostEntryStateResult{Updated: 2}
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodPost, "/api/plugins/p/host/entries/state", `{"ids":["7","8","7"],"read":true,"starred":false}`))
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.Equal(t, []string{"7", "8", "7"}, fake.gotState.IDs)
	require.NotNil(t, fake.gotState.Read)
	require.True(t, *fake.gotState.Read)
	require.NotNil(t, fake.gotState.Starred)
	require.False(t, *fake.gotState.Starred)
	require.JSONEq(t, `{"updated":2}`, rec.Body.String())

	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodPost, "/api/plugins/p/host/entries/mark-all-read", `{"folderId":"11","before":"2026-12-30T00:00:00Z"}`))
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.Equal(t, "11", fake.gotMarkAll.FolderID)
	require.Equal(t, "2026-12-30T00:00:00Z", fake.gotMarkAll.Before)

	// 非法 JSON → 400。
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodPost, "/api/plugins/p/host/entries/state", `{`))
	require.Equal(t, http.StatusBadRequest, rec.Code)
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodPost, "/api/plugins/p/host/entries/mark-all-read", `{`))
	require.Equal(t, http.StatusBadRequest, rec.Code)

	// 新建订阅 / 修改 / 移动 / 删除。
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodPost, "/api/plugins/p/host/feeds", `{"url":"https://x.example/rss","title":"我的订阅"}`))
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.Equal(t, "https://x.example/rss", fake.gotFeed.URL)
	require.Equal(t, "我的订阅", fake.gotFeed.Title)

	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodPut, "/api/plugins/p/host/feeds/101", `{"title":"改名"}`))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, "101", fake.gotFeedID)

	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodPost, "/api/plugins/p/host/feeds/101/move", `{"folderId":"11"}`))
	require.Equal(t, http.StatusOK, rec.Code)

	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodDelete, "/api/plugins/p/host/feeds/101", ""))
	require.Equal(t, http.StatusOK, rec.Code)

	// 文件夹新建 / 移动 / 删除。
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodPost, "/api/plugins/p/host/folders", `{"name":"Tech"}`))
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())

	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodPost, "/api/plugins/p/host/folders/21/move", `{"parentId":"5"}`))
	require.Equal(t, http.StatusOK, rec.Code)

	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodDelete, "/api/plugins/p/host/folders/21", ""))
	require.Equal(t, http.StatusOK, rec.Code)

	// 规则新建 / 启停 / 删除（revert=true）。
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodPost, "/api/plugins/p/host/filters", `{"name":"R"}`))
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())

	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodPost, "/api/plugins/p/host/filters/31/toggle", `{"enabled":false}`))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, false, fake.gotToggle)

	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodDelete, "/api/plugins/p/host/filters/31?revert=true", ""))
	require.Equal(t, http.StatusOK, rec.Code)
	require.True(t, fake.gotRevert)

	// 凭证读 / 写。
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodGet, "/api/plugins/p/host/credentials?site=bilibili", ""))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, "bilibili", fake.gotCredentialsSite)
	require.JSONEq(t, `{"values":{"token":"abc"}}`, rec.Body.String())

	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, jsonRequest(http.MethodPut, "/api/plugins/p/host/credentials?site=bilibili", `{"values":{"apiKey":"k-1"}}`))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, "bilibili", fake.gotCredentialsSite)
	require.Equal(t, "k-1", fake.gotCredentialsValues["apiKey"])
}

func TestPluginHostWriteHandler_ErrorMapping(t *testing.T) {
	cases := []struct {
		name string
		err  error
		want int
	}{
		{"plugin not found", service.ErrPluginNotFound, http.StatusNotFound},
		{"plugin disabled", service.ErrPluginDisabled, http.StatusForbidden},
		{"permission denied", service.ErrPluginCapabilityNotGranted, http.StatusForbidden},
		{"credential site undeclared", service.ErrPluginCredentialSiteUndeclared, http.StatusForbidden},
		{"target not found", service.ErrNotFound, http.StatusNotFound},
		{"invalid", service.ErrInvalid, http.StatusBadRequest},
		{"write unavailable", service.ErrPluginHostWriteUnavailable, http.StatusServiceUnavailable},
		{"unexpected", errors.New("db exploded"), http.StatusInternalServerError},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			fake := &fakeHostWriteAPI{err: tc.err}
			e := newHostWriteHTTP(fake)
			targets := []struct {
				method, target, body string
			}{
				{http.MethodPost, "/api/plugins/p/host/feeds", `{"url":"https://x.example/rss"}`},
				{http.MethodPost, "/api/plugins/p/host/folders", `{"name":"Tech"}`},
				{http.MethodPost, "/api/plugins/p/host/filters", `{"name":"R"}`},
				{http.MethodPost, "/api/plugins/p/host/entries/7/read", `{"read":true}`},
				{http.MethodPost, "/api/plugins/p/host/entries/state", `{"ids":["7"],"read":true}`},
				{http.MethodPost, "/api/plugins/p/host/entries/mark-all-read", `{"feedId":"1"}`},
				{http.MethodGet, "/api/plugins/p/host/credentials?site=bilibili", ""},
			}
			for _, target := range targets {
				rec := httptest.NewRecorder()
				e.ServeHTTP(rec, jsonRequest(target.method, target.target, target.body))
				require.Equal(t, tc.want, rec.Code, target.target)
				var resp map[string]string
				require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp), target.target)
				require.NotEmpty(t, resp["error"], target.target)
				require.NotContains(t, resp["error"], "db exploded", "内部错误不泄露细节")
			}
		})
	}
}

func TestPluginHostWriteHandler_RecommendationSignals(t *testing.T) {
	fake := &fakeHostWriteAPI{impressionsRecorded: 2}
	e := newHostWriteHTTP(fake)

	req := httptest.NewRequest(http.MethodPost, "/api/plugins/demo/host/entries/impressions",
		strings.NewReader(`{"entryIds":["42","43"]}`))
	req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.Equal(t, []string{"42", "43"}, fake.gotImpressionIDs)
	require.JSONEq(t, `{"recorded":2}`, rec.Body.String())

	req = httptest.NewRequest(http.MethodPost, "/api/plugins/demo/host/entries/42/dwell",
		strings.NewReader(`{"dwellMs":5000}`))
	req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.Equal(t, "42", fake.gotDwellEntryID)
	require.Equal(t, int64(5000), fake.gotDwellMs)
	require.JSONEq(t, `{"recorded":true}`, rec.Body.String())

	// 非法 JSON 直接 400，不触达服务。
	req = httptest.NewRequest(http.MethodPost, "/api/plugins/demo/host/entries/42/dwell", strings.NewReader(`{"dwellMs":`))
	req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusBadRequest, rec.Code)

	// 服务返回参数错误时映射成 400。
	fake.err = service.ErrInvalid
	req = httptest.NewRequest(http.MethodPost, "/api/plugins/demo/host/entries/42/dwell", strings.NewReader(`{"dwellMs":-1}`))
	req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}
