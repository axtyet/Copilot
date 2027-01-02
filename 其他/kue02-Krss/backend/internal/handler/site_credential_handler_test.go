package handler_test

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/handler"
	"krss/backend/internal/service"
)

type fakeCredentialService struct {
	view        service.FavoriteCredentialView
	savedCookie string
	savedFields map[string]string
	savedSource string
	updated     map[string]string
	updatedSite string
	updatedID   string
}

func (f *fakeCredentialService) GetCredentialView(_ context.Context, _ string) (service.FavoriteCredentialView, error) {
	return f.view, nil
}

func (f *fakeCredentialService) SaveSiteCookie(_ context.Context, site, _, cookie string) (service.FavoriteCookieAccount, error) {
	f.savedCookie = cookie
	return service.FavoriteCookieAccount{Site: site, Cookie: cookie}, nil
}

func (f *fakeCredentialService) DeleteSiteCookieAccount(_ context.Context, _, _ string) error {
	return nil
}

func (f *fakeCredentialService) LogoutSiteCookieAccounts(_ context.Context, _ string) error {
	return nil
}

func (f *fakeCredentialService) ListCredentialLibrary(_ context.Context) (service.CredentialLibraryView, error) {
	return service.CredentialLibraryView{Sites: []service.CredentialLibrarySite{
		{Site: "bilibili", Accounts: []service.CredentialLibraryAccount{{Site: "bilibili", ID: "ck_1", Label: "主号", Primary: true}}},
		{Site: "zhihu", Accounts: []service.CredentialLibraryAccount{}},
	}}, nil
}

func (f *fakeCredentialService) SetPrimaryCredentialAccount(_ context.Context, _, _ string) error {
	return nil
}

func (f *fakeCredentialService) UpdateSiteCredentialAccountFields(_ context.Context, site, accountID string, values map[string]string) (service.FavoriteCookieAccount, error) {
	f.updatedSite, f.updatedID, f.updated = site, accountID, values
	return service.FavoriteCookieAccount{Site: site, ID: accountID}, nil
}

func (f *fakeCredentialService) SaveCredentialFields(_ context.Context, site, label, source string, fields map[string]string) (service.FavoriteCookieAccount, error) {
	f.savedFields, f.savedSource = fields, source
	return service.FavoriteCookieAccount{Site: site, Fields: fields}, nil
}

// TestSiteCredentialHandler_GetReturnsFields GET /site-credentials/:site 响应同时带顶层 cookie 与完整 fields 字段表。
func TestSiteCredentialHandler_GetReturnsFields(t *testing.T) {
	e := newTestEcho()
	fake := &fakeCredentialService{view: service.FavoriteCredentialView{
		Site:       "bilibili",
		Cookie:     "SESSDATA=one",
		Fields:     map[string]string{"cookie": "SESSDATA=one", "token": "bili-token-1"},
		Configured: true,
	}}
	handler.NewSiteCredentialHandler(fake).RegisterRoutes(e.Group(""))

	req := newJSONRequest(http.MethodGet, "/site-credentials/bilibili", nil)
	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusOK, rec.Code)

	var resp service.FavoriteCredentialView
	parseJSONResponse(t, rec, &resp)
	require.Equal(t, "SESSDATA=one", resp.Cookie)
	require.Equal(t, "SESSDATA=one", resp.Fields["cookie"])
	require.Equal(t, "bili-token-1", resp.Fields["token"])
}

// TestSiteCredentialHandler_UpdateAccountFields PUT fields 接口把字段更新转发给服务，响应为脱敏后的凭证库视图。
func TestSiteCredentialHandler_UpdateAccountFields(t *testing.T) {
	e := newTestEcho()
	fake := &fakeCredentialService{}
	handler.NewSiteCredentialHandler(fake).RegisterRoutes(e.Group(""))

	req := newJSONRequest(http.MethodPut, "/site-credentials/deepl.com/accounts/fa_1/fields", map[string]any{
		"values": map[string]string{"apiKey": "new-secret"},
	})
	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, "deepl.com", fake.updatedSite)
	require.Equal(t, "fa_1", fake.updatedID)
	require.Equal(t, "new-secret", fake.updated["apiKey"])

	var resp service.CredentialLibraryView
	parseJSONResponse(t, rec, &resp)
	require.Len(t, resp.Sites, 2)
}

// TestSiteCredentialHandler_SetFields PUT fields 走通用字段表派发；响应回传当前视图。
func TestSiteCredentialHandler_SetFields(t *testing.T) {
	e := newTestEcho()
	fake := &fakeCredentialService{view: service.FavoriteCredentialView{
		Site:       "githubstars",
		Fields:     map[string]string{"token": "ghp_x"},
		Configured: true,
	}}
	handler.NewSiteCredentialHandler(fake).RegisterRoutes(e.Group(""))

	req := newJSONRequest(http.MethodPut, "/site-credentials/githubstars", map[string]any{
		"label":  "GitHub 账号",
		"fields": map[string]string{"token": "ghp_x"},
	})
	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, "ghp_x", fake.savedFields["token"])
	require.Empty(t, fake.savedSource)

	var resp service.FavoriteCredentialView
	parseJSONResponse(t, rec, &resp)
	require.True(t, resp.Configured)
}

// TestSiteCredentialHandler_SetCookieLegacy 未带 fields 时完全保持旧 cookie 行为，不派发字段表保存。
func TestSiteCredentialHandler_SetCookieLegacy(t *testing.T) {
	e := newTestEcho()
	fake := &fakeCredentialService{}
	handler.NewSiteCredentialHandler(fake).RegisterRoutes(e.Group(""))

	req := newJSONRequest(http.MethodPut, "/site-credentials/bilibili", map[string]any{
		"cookie": "SESSDATA=one",
	})
	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, "SESSDATA=one", fake.savedCookie)
	require.Nil(t, fake.savedFields)
}
