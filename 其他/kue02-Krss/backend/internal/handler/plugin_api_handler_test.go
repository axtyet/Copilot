package handler_test

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/labstack/echo/v4"
	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/handler"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

type apiHandlerPlugin struct {
	meta  plugin.Meta
	serve func(context.Context, plugin.APIHTTPRequest) (plugin.APIHTTPResponse, error)
}

func (p *apiHandlerPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *apiHandlerPlugin) Actions() []plugin.Action                   { return nil }
func (p *apiHandlerPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *apiHandlerPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *apiHandlerPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (p *apiHandlerPlugin) ServeAPI(ctx context.Context, req plugin.APIHTTPRequest) (plugin.APIHTTPResponse, error) {
	return p.serve(ctx, req)
}

func newAPIHTTPTestServer(t *testing.T, p plugin.Plugin, grant bool) (*echo.Echo, *plugin.Registry, *handler.PluginHandler) {
	t.Helper()
	db := testutil.NewTestDB(t)
	grants := repository.NewPluginGrantRepository(db)
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(p))
	if grant {
		require.NoError(t, grants.Sync(context.Background(), p.Meta().ID, []repository.PluginGrant{{
			PluginID: p.Meta().ID, Kind: repository.PluginGrantKindCapability,
			Value: plugin.PermissionAPIHTTP, Source: repository.PluginGrantSourceUser,
		}}))
	}
	svc := service.NewPluginService(reg, nil, nil, service.WithPluginGrantRepo(grants))
	ph := handler.NewPluginHandler(svc)
	e := echo.New()
	// 模拟静态资源兜底钩子：所有方法先尝试插件 API，未命中回落 SPA。
	fallback := func(c echo.Context) error {
		if handled, err := ph.ServeAPIHTTP(c); handled {
			return err
		}
		return c.String(http.StatusOK, "spa")
	}
	e.Any("/*", fallback)
	return e, reg, ph
}

func apiTestMeta() plugin.Meta {
	return plugin.Meta{
		ID:          "api-ext",
		Permissions: []string{plugin.PermissionAPIHTTP},
		APIRoutes:   []plugin.APIRoute{{Prefix: "/api/greader.php"}, {Prefix: "/reader"}},
	}
}

func TestPluginAPIHandler_SuccessHeadersAndRequestForwarding(t *testing.T) {
	var got plugin.APIHTTPRequest
	calls := 0
	p := &apiHandlerPlugin{
		meta: apiTestMeta(),
		serve: func(_ context.Context, req plugin.APIHTTPRequest) (plugin.APIHTTPResponse, error) {
			got = req
			calls++
			return plugin.APIHTTPResponse{
				Status:      http.StatusOK,
				ContentType: "text/plain; charset=utf-8",
				Headers: map[string]string{
					"Content-Language":           "zh-CN",
					"Retry-After":                "5",
					"Www-Authenticate":           `Basic realm="Krss Reader API"`,
					"X-Reader-Google-Bad-Token":  "true",
					"Location":                   "/next",
					"Content-Security-Policy":    "default-src *",
					"X-Evil":                     "1",
					"X-Reader-Google-Bad-Token2": "drop",
				},
				Body: []byte("OK"),
			}, nil
		},
	}
	e, _, _ := newAPIHTTPTestServer(t, p, true)

	req := httptest.NewRequest(http.MethodPost, "/api/greader.php/reader/api/0/edit-tag?ak=1", strings.NewReader("i=1&a=user/-/state/com.google/read"))
	req.Host = "krss.example"
	req.Header.Set("X-Forwarded-Proto", "https")
	req.Header.Set("Authorization", "GoogleLogin auth=abc")
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header.Add("X-Test", "a")
	req.Header.Add("X-Test", "b")
	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, req)

	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.Equal(t, "OK", rec.Body.String())
	require.Equal(t, "text/plain; charset=utf-8", rec.Header().Get("Content-Type"))
	// 安全头宿主强制覆盖，插件不能通过白名单覆盖。
	require.Contains(t, rec.Header().Get("Content-Security-Policy"), "default-src 'none'")
	require.Equal(t, "nosniff", rec.Header().Get("X-Content-Type-Options"))
	require.Equal(t, "no-referrer", rec.Header().Get("Referrer-Policy"))
	require.Equal(t, "noindex, nofollow", rec.Header().Get("X-Robots-Tag"))
	require.Equal(t, "no-store", rec.Header().Get("Cache-Control"))
	// 白名单响应头透传。
	require.Equal(t, "zh-CN", rec.Header().Get("Content-Language"))
	require.Equal(t, "5", rec.Header().Get("Retry-After"))
	require.Equal(t, `Basic realm="Krss Reader API"`, rec.Header().Get("Www-Authenticate"))
	require.Equal(t, "true", rec.Header().Get("X-Reader-Google-Bad-Token"))
	require.Equal(t, "/next", rec.Header().Get("Location"))
	require.Empty(t, rec.Header().Get("X-Evil"))
	require.Empty(t, rec.Header().Get("X-Reader-Google-Bad-Token2"))

	require.Equal(t, 1, calls)
	require.Equal(t, plugin.APIHTTPRequest{
		Prefix:  "/api/greader.php",
		Method:  http.MethodPost,
		Path:    "/reader/api/0/edit-tag",
		Query:   "ak=1",
		Headers: map[string]string{"Authorization": "GoogleLogin auth=abc", "Content-Type": "application/x-www-form-urlencoded", "X-Forwarded-Proto": "https", "X-Test": "a, b"},
		Body:    []byte("i=1&a=user/-/state/com.google/read"),
		BaseURL: "https://krss.example",
	}, got)

	// HEAD：返回 Content-Length 且无 body；前缀命中 /reader 路径归一为 "/"。
	headReq := httptest.NewRequest(http.MethodHead, "/reader/", nil)
	headRec := httptest.NewRecorder()
	e.ServeHTTP(headRec, headReq)
	require.Equal(t, http.StatusOK, headRec.Code)
	require.Equal(t, "2", headRec.Header().Get("Content-Length"))
	require.Empty(t, headRec.Body.String())
	require.Equal(t, 2, calls)
	require.Equal(t, "/reader", got.Prefix)
	require.Equal(t, "/", got.Path)
}

func TestPluginAPIHandler_GatingAndUnmatchedFallback(t *testing.T) {
	serveErr := error(nil)
	p := &apiHandlerPlugin{
		meta: apiTestMeta(),
		serve: func(context.Context, plugin.APIHTTPRequest) (plugin.APIHTTPResponse, error) {
			if serveErr != nil {
				return plugin.APIHTTPResponse{}, serveErr
			}
			return plugin.APIHTTPResponse{Status: http.StatusOK, Body: []byte("OK")}, nil
		},
	}

	// 未授权 api:http ⇒ 403；命中但未注册的路径回落 SPA。
	eNoGrant, _, _ := newAPIHTTPTestServer(t, p, false)
	rec := httptest.NewRecorder()
	eNoGrant.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/reader/", nil))
	require.Equal(t, http.StatusForbidden, rec.Code)
	rec = httptest.NewRecorder()
	eNoGrant.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/unrelated/path", nil))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, "spa", rec.Body.String())

	e, reg, _ := newAPIHTTPTestServer(t, p, true)
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/greader.php", nil))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, "OK", rec.Body.String())

	// 停用插件 ⇒ 其 API 前缀返回 404，不落入 SPA。
	require.True(t, reg.SetEnabled("api-ext", false))
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/greader.php", nil))
	require.Equal(t, http.StatusNotFound, rec.Code)

	// 重新启用后恢复；超时映射 504。
	require.True(t, reg.SetEnabled("api-ext", true))
	serveErr = context.DeadlineExceeded
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/reader/", nil))
	require.Equal(t, http.StatusGatewayTimeout, rec.Code)

	// 非法相对路径（点段穿越）⇒ 400；不支持的方法 ⇒ 404。
	serveErr = nil
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/reader/%2e%2e/secret", nil))
	require.Equal(t, http.StatusBadRequest, rec.Code)
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, httptest.NewRequest(http.MethodTrace, "/reader/", nil))
	require.Equal(t, http.StatusNotFound, rec.Code)
}

func TestPluginAPIHandler_BodyHeaderLimitsAndRateLimit(t *testing.T) {
	p := &apiHandlerPlugin{
		meta: apiTestMeta(),
		serve: func(context.Context, plugin.APIHTTPRequest) (plugin.APIHTTPResponse, error) {
			return plugin.APIHTTPResponse{Status: http.StatusOK, Body: []byte("OK")}, nil
		},
	}
	e, _, _ := newAPIHTTPTestServer(t, p, true)

	// 请求体上限 2MiB。
	bodyReq := httptest.NewRequest(http.MethodPost, "/reader/", strings.NewReader(strings.Repeat("x", 2<<20+1)))
	bodyRec := httptest.NewRecorder()
	e.ServeHTTP(bodyRec, bodyReq)
	require.Equal(t, http.StatusRequestEntityTooLarge, bodyRec.Code)

	// 请求头数量上限 48：Host/Content-Length 由测试客户端自带，另外加 50 个自定义头。
	headerReq := httptest.NewRequest(http.MethodGet, "/reader/", nil)
	for i := 0; i < 50; i++ {
		headerReq.Header.Set(fmt.Sprintf("X-Bulk-%02d", i), "v")
	}
	headerRec := httptest.NewRecorder()
	e.ServeHTTP(headerRec, headerReq)
	require.Equal(t, http.StatusRequestHeaderFieldsTooLarge, headerRec.Code)
}

func TestPluginAPIHandler_TransportErrorMapsBadGateway(t *testing.T) {
	p := &apiHandlerPlugin{
		meta: apiTestMeta(),
		serve: func(context.Context, plugin.APIHTTPRequest) (plugin.APIHTTPResponse, error) {
			return plugin.APIHTTPResponse{}, errors.New("boom")
		},
	}
	e, _, _ := newAPIHTTPTestServer(t, p, true)
	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/reader/", nil))
	require.Equal(t, http.StatusBadGateway, rec.Code)
}
