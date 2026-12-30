package handler_test

import (
	"context"
	"errors"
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

type publicHandlerPlugin struct {
	meta  plugin.Meta
	serve func(context.Context, plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error)
}

func (p *publicHandlerPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *publicHandlerPlugin) Actions() []plugin.Action                   { return nil }
func (p *publicHandlerPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *publicHandlerPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *publicHandlerPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (p *publicHandlerPlugin) ServePublic(ctx context.Context, req plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error) {
	return p.serve(ctx, req)
}

func newPublicHTTPTestServer(t *testing.T, p plugin.Plugin, grant bool) (*echo.Echo, *plugin.Registry, *handler.PluginHandler) {
	t.Helper()
	db := testutil.NewTestDB(t)
	grants := repository.NewPluginGrantRepository(db)
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(p))
	if grant {
		require.NoError(t, grants.Sync(context.Background(), p.Meta().ID, []repository.PluginGrant{{
			PluginID: p.Meta().ID, Kind: repository.PluginGrantKindCapability,
			Value: plugin.PermissionPublicHTTP, Source: repository.PluginGrantSourceUser,
		}}))
	}
	svc := service.NewPluginService(reg, nil, nil, service.WithPluginGrantRepo(grants))
	ph := handler.NewPluginHandler(svc)
	e := echo.New()
	// 模拟静态资源兜底钩子：所有方法都先试公开路由，未命中回落 SPA。
	fallback := func(c echo.Context) error {
		if handled, err := ph.ServePublicHTTP(c); handled {
			return err
		}
		return c.String(http.StatusOK, "spa")
	}
	e.GET("/*", fallback)
	e.HEAD("/*", fallback)
	e.POST("/*", fallback)
	return e, reg, ph
}

func TestPluginPublicHandler_SuccessHeadersAndHEAD(t *testing.T) {
	var got plugin.PublicHTTPRequest
	p := &publicHandlerPlugin{
		meta: plugin.Meta{
			ID: "pub-ext", Permissions: []string{plugin.PermissionPublicHTTP},
			PublicRoutes: []plugin.PublicRoute{{Prefix: "/share"}},
		},
		serve: func(_ context.Context, req plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error) {
			got = req
			return plugin.PublicHTTPResponse{
				Status:      http.StatusOK,
				ContentType: "text/html; charset=utf-8",
				Headers:     map[string]string{"Content-Language": "zh-CN", "Set-Cookie": "evil=1", "X-Evil": "1"},
				Body:        []byte("<html>公开分享</html>"),
			}, nil
		},
	}
	e, _, _ := newPublicHTTPTestServer(t, p, true)

	req := httptest.NewRequest(http.MethodGet, "/share/t/abc/json?x=1", nil)
	req.Host = "krss.example"
	req.Header.Set("X-Forwarded-Proto", "https")
	req.Header.Set("Accept", "text/html")
	req.Header.Set("Cookie", "session=secret")
	req.Header.Set("Authorization", "Bearer secret")
	req.Header.Set("X-Forwarded-For", "1.2.3.4")
	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.Equal(t, "<html>公开分享</html>", rec.Body.String())

	// 安全头统一由宿主覆盖。
	require.Contains(t, rec.Header().Get("Content-Security-Policy"), "default-src 'none'")
	require.Equal(t, "nosniff", rec.Header().Get("X-Content-Type-Options"))
	require.Equal(t, "no-referrer", rec.Header().Get("Referrer-Policy"))
	require.Equal(t, "noindex, nofollow", rec.Header().Get("X-Robots-Tag"))
	require.Equal(t, "no-store", rec.Header().Get("Cache-Control"))
	require.Equal(t, "text/html; charset=utf-8", rec.Header().Get("Content-Type"))
	require.Equal(t, "zh-CN", rec.Header().Get("Content-Language"))
	require.Empty(t, rec.Header().Get("Set-Cookie"), "不得透传插件 Set-Cookie")
	require.Empty(t, rec.Header().Get("X-Evil"), "不得透传白名单外响应头")

	// 转发字段：相对路径/query/method/baseUrl+白名单头；Cookie/Authorization/XFF 不转发。
	require.Equal(t, http.MethodGet, got.Method)
	require.Equal(t, "/t/abc/json", got.Path)
	require.Equal(t, "x=1", got.Query)
	require.Equal(t, "https://krss.example", got.BaseURL)
	require.Equal(t, "text/html", got.Headers["Accept"])
	_, hasCookie := got.Headers["Cookie"]
	_, hasAuth := got.Headers["Authorization"]
	_, hasXFF := got.Headers["X-Forwarded-For"]
	require.False(t, hasCookie)
	require.False(t, hasAuth)
	require.False(t, hasXFF)

	// HEAD：同状态/类型/长度，但不写 body。
	headReq := httptest.NewRequest(http.MethodHead, "/share/t/abc", nil)
	headReq.Host = "krss.example"
	headRec := httptest.NewRecorder()
	e.ServeHTTP(headRec, headReq)
	require.Equal(t, http.StatusOK, headRec.Code)
	require.Equal(t, "text/html; charset=utf-8", headRec.Header().Get("Content-Type"))
	require.Equal(t, "25", headRec.Header().Get("Content-Length"))
	require.Empty(t, headRec.Body.String())

	// 未命中公开前缀：交回静态/SPA 兜底；/shares 不误命中 /share。
	spaRec := httptest.NewRecorder()
	e.ServeHTTP(spaRec, httptest.NewRequest(http.MethodGet, "/shares/t/abc", nil))
	require.Equal(t, http.StatusOK, spaRec.Code)
	require.Equal(t, "spa", spaRec.Body.String())
}

func TestPluginPublicHandler_MethodPathAndErrorMapping(t *testing.T) {
	p := &publicHandlerPlugin{
		meta: plugin.Meta{
			ID: "pub-ext", Permissions: []string{plugin.PermissionPublicHTTP},
			PublicRoutes: []plugin.PublicRoute{{Prefix: "/share"}},
		},
		serve: func(context.Context, plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error) {
			return plugin.PublicHTTPResponse{Status: 200, Body: []byte("ok")}, nil
		},
	}
	e, reg, _ := newPublicHTTPTestServer(t, p, true)

	// 非 GET/HEAD → 405 + Allow。
	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/share/t/abc", nil))
	require.Equal(t, http.StatusMethodNotAllowed, rec.Code)
	require.Equal(t, "GET, HEAD", rec.Header().Get("Allow"))

	// 目录穿越形态在宿主就被拒绝（不转给插件）。
	for _, target := range []string{"/share/%2e%2e/secret", "/share/a/%2e%2e/b", "/share/a//b", "/share/t/abc//"} {
		rec := httptest.NewRecorder()
		e.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, target, nil))
		require.Equal(t, http.StatusBadRequest, rec.Code, target)
	}
	// 单个尾斜杠放宽（旧 /share/:token/ 也命中），转发给插件。
	for _, target := range []string{"/share/t/abc/", "/share/t/abc/json/"} {
		rec := httptest.NewRecorder()
		e.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, target, nil))
		require.Equal(t, http.StatusOK, rec.Code, target)
	}

	// 插件返回错误 → 502（不泄露内部错误文本）。
	errPlugin := &publicHandlerPlugin{
		meta: p.meta,
		serve: func(context.Context, plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error) {
			return plugin.PublicHTTPResponse{}, errors.New("internal secret detail")
		},
	}
	eErr, _, _ := newPublicHTTPTestServer(t, errPlugin, true)
	rec = httptest.NewRecorder()
	eErr.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/share/t/abc", nil))
	require.Equal(t, http.StatusBadGateway, rec.Code)
	require.NotContains(t, rec.Body.String(), "secret")

	// 响应体超 4MiB → 502。
	bigPlugin := &publicHandlerPlugin{
		meta: p.meta,
		serve: func(context.Context, plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error) {
			return plugin.PublicHTTPResponse{Status: 200, Body: []byte(strings.Repeat("x", (4<<20)+1))}, nil
		},
	}
	eBig, _, _ := newPublicHTTPTestServer(t, bigPlugin, true)
	rec = httptest.NewRecorder()
	eBig.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/share/t/abc", nil))
	require.Equal(t, http.StatusBadGateway, rec.Code)

	// 未实现 PublicHTTPProvider → 501。
	noProvider, _, _ := newPublicHTTPTestServer(t, noProviderPlugin{}, true)
	rec = httptest.NewRecorder()
	noProvider.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/share/t/abc", nil))
	require.Equal(t, http.StatusNotImplemented, rec.Code)

	// 停用插件仍命中前缀但返回 404（不落 SPA 200）。
	require.True(t, reg.SetEnabled("pub-ext", false))
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/share/t/abc", nil))
	require.Equal(t, http.StatusNotFound, rec.Code)
	require.NotEqual(t, "spa", rec.Body.String())

	// 已停用后，即使 /share2 不命中；/share 命中。
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/share", nil))
	require.Equal(t, http.StatusNotFound, rec.Code)
}

type noProviderPlugin struct{}

func (noProviderPlugin) Meta() plugin.Meta {
	return plugin.Meta{
		ID: "no-provider", Permissions: []string{plugin.PermissionPublicHTTP},
		PublicRoutes: []plugin.PublicRoute{{Prefix: "/share"}},
	}
}
func (noProviderPlugin) Actions() []plugin.Action                   { return nil }
func (noProviderPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (noProviderPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (noProviderPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

func TestPluginPublicHandler_Unauthorized403AndLimiter429(t *testing.T) {
	p := &publicHandlerPlugin{
		meta: plugin.Meta{
			ID: "pub-ext", Permissions: []string{plugin.PermissionPublicHTTP},
			PublicRoutes: []plugin.PublicRoute{{Prefix: "/share"}},
		},
		serve: func(context.Context, plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error) {
			return plugin.PublicHTTPResponse{Status: 200, Body: []byte("ok")}, nil
		},
	}
	// 未授权 public:http → 403。
	eNoGrant, _, _ := newPublicHTTPTestServer(t, p, false)
	rec := httptest.NewRecorder()
	eNoGrant.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/share/t/abc", nil))
	require.Equal(t, http.StatusForbidden, rec.Code)

	// 已授权：突发 20 次后第 21 次 429 + Retry-After；伪造 X-Forwarded-For 不能换桶。
	e, _, _ := newPublicHTTPTestServer(t, p, true)
	for i := 0; i < 20; i++ {
		req := httptest.NewRequest(http.MethodGet, "/share/t/abc", nil)
		req.RemoteAddr = "198.51.100.7:1234"
		req.Header.Set("X-Forwarded-For", "203.0.113."+string(rune('1'+i%9)))
		rec := httptest.NewRecorder()
		e.ServeHTTP(rec, req)
		require.Equal(t, http.StatusOK, rec.Code, "第 %d 次应放行", i+1)
	}
	req := httptest.NewRequest(http.MethodGet, "/share/t/abc", nil)
	req.RemoteAddr = "198.51.100.7:5678"
	req.Header.Set("X-Forwarded-For", "203.0.113.99")
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusTooManyRequests, rec.Code)
	require.NotEmpty(t, rec.Header().Get("Retry-After"))

	// 其他客户端 IP 不受影响。
	other := httptest.NewRequest(http.MethodGet, "/share/t/abc", nil)
	other.RemoteAddr = "198.51.100.8:1234"
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, other)
	require.Equal(t, http.StatusOK, rec.Code)
}
