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
