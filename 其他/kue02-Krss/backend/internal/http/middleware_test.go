package http_test

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/labstack/echo/v4"
	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"
	gh "krss/backend/internal/http"

	"krss/backend/internal/service/mock"
)

func TestJWTAuthMiddleware(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockAuth := mock.NewMockAuthService(ctrl)
	middleware := gh.JWTAuthMiddleware(mockAuth)

	e := echo.New()
	handler := func(c echo.Context) error {
		return c.String(http.StatusOK, "ok")
	}

	t.Run("MissingAuth", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/", nil)
		rec := httptest.NewRecorder()
		c := e.NewContext(req, rec)

		err := middleware(handler)(c)
		require.NoError(t, err)
		require.Equal(t, http.StatusUnauthorized, rec.Code)
	})

	t.Run("InvalidToken", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/", nil)
		req.Header.Set("Authorization", "Bearer invalid-token")
		req.AddCookie(&http.Cookie{Name: gh.AuthCookieName, Value: "stale-cookie"})
		rec := httptest.NewRecorder()
		c := e.NewContext(req, rec)

		mockAuth.EXPECT().ValidateToken("invalid-token").Return(false, nil)
		mockAuth.EXPECT().ValidateToken("stale-cookie").Return(false, nil)

		err := middleware(handler)(c)
		require.NoError(t, err)
		require.Equal(t, http.StatusUnauthorized, rec.Code)

		cookies := rec.Result().Cookies()
		var authCookie *http.Cookie
		for _, cookie := range cookies {
			if cookie.Name == gh.AuthCookieName {
				authCookie = cookie
				break
			}
		}
		require.NotNil(t, authCookie)
		require.Equal(t, "", authCookie.Value)
		require.Equal(t, -1, authCookie.MaxAge)
	})

	t.Run("ValidateTokenError", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/", nil)
		req.Header.Set("Authorization", "Bearer error-token")
		rec := httptest.NewRecorder()
		c := e.NewContext(req, rec)

		mockAuth.EXPECT().ValidateToken("error-token").Return(false, errors.New("validate failed"))

		err := middleware(handler)(c)
		require.NoError(t, err)
		require.Equal(t, http.StatusUnauthorized, rec.Code)
	})

	t.Run("ValidTokenHeader", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/", nil)
		req.Header.Set("Authorization", "Bearer valid-token")
		rec := httptest.NewRecorder()
		c := e.NewContext(req, rec)

		mockAuth.EXPECT().ValidateToken("valid-token").Return(true, nil)

		err := middleware(handler)(c)
		require.NoError(t, err)
		require.Equal(t, http.StatusOK, rec.Code)
		require.Equal(t, "ok", rec.Body.String())
	})

	t.Run("ValidTokenCookie", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/", nil)
		req.AddCookie(&http.Cookie{Name: gh.AuthCookieName, Value: "cookie-token"})
		rec := httptest.NewRecorder()
		c := e.NewContext(req, rec)

		mockAuth.EXPECT().ValidateToken("cookie-token").Return(true, nil)

		err := middleware(handler)(c)
		require.NoError(t, err)
		require.Equal(t, http.StatusOK, rec.Code)
	})

	t.Run("QueryTokenOnMediaProxy", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/api/proxy/image/abc?token=query-token", nil)
		rec := httptest.NewRecorder()
		c := e.NewContext(req, rec)

		mockAuth.EXPECT().ValidateToken("query-token").Return(true, nil)

		err := middleware(handler)(c)
		require.NoError(t, err)
		require.Equal(t, http.StatusOK, rec.Code)
	})

	t.Run("QueryTokenRejectedOutsideMediaProxy", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/api/entries?token=query-token", nil)
		rec := httptest.NewRecorder()
		c := e.NewContext(req, rec)

		err := middleware(handler)(c)
		require.NoError(t, err)
		require.Equal(t, http.StatusUnauthorized, rec.Code)
	})
}

// TestJWTAuthMiddleware_TokenFallbackOrder 媒体代理路径按 Authorization → cookie → query
// 的顺序取第一个有效 token；前面的来源无效时继续回退后面的，任一有效即放行且不清 cookie。
func TestJWTAuthMiddleware_TokenFallbackOrder(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockAuth := mock.NewMockAuthService(ctrl)
	middleware := gh.JWTAuthMiddleware(mockAuth)
	e := echo.New()
	handler := func(c echo.Context) error { return c.String(http.StatusOK, "ok") }

	call := func(req *http.Request) *httptest.ResponseRecorder {
		rec := httptest.NewRecorder()
		require.NoError(t, middleware(handler)(e.NewContext(req, rec)))
		return rec
	}

	// ① cookie 失效、query token 有效：放行，且不能清掉 cookie。
	t.Run("InvalidCookieFallsBackToQuery", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/api/proxy/image/abc?token=query-token", nil)
		req.AddCookie(&http.Cookie{Name: gh.AuthCookieName, Value: "stale-cookie"})
		mockAuth.EXPECT().ValidateToken("stale-cookie").Return(false, nil)
		mockAuth.EXPECT().ValidateToken("query-token").Return(true, nil)

		rec := call(req)
		require.Equal(t, http.StatusOK, rec.Code)
		for _, cookie := range rec.Result().Cookies() {
			require.NotEqual(t, gh.AuthCookieName, cookie.Name, "有效放行时不许清 cookie")
		}
	})

	// ② Authorization 失效、cookie 有效：放行（媒体路径与非媒体路径都回退 cookie）。
	t.Run("InvalidHeaderFallsBackToCookie", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/api/proxy/image/abc", nil)
		req.Header.Set("Authorization", "Bearer bad-header")
		req.AddCookie(&http.Cookie{Name: gh.AuthCookieName, Value: "cookie-token"})
		mockAuth.EXPECT().ValidateToken("bad-header").Return(false, nil)
		mockAuth.EXPECT().ValidateToken("cookie-token").Return(true, nil)

		rec := call(req)
		require.Equal(t, http.StatusOK, rec.Code)
	})

	// ③ Authorization 失效、cookie 也失效，query 有效：放行。
	t.Run("InvalidHeaderAndCookieFallbackToQuery", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/api/proxy/image/abc?token=query-token", nil)
		req.Header.Set("Authorization", "Bearer bad-header")
		req.AddCookie(&http.Cookie{Name: gh.AuthCookieName, Value: "stale-cookie"})
		mockAuth.EXPECT().ValidateToken("bad-header").Return(false, nil)
		mockAuth.EXPECT().ValidateToken("stale-cookie").Return(false, nil)
		mockAuth.EXPECT().ValidateToken("query-token").Return(true, nil)

		rec := call(req)
		require.Equal(t, http.StatusOK, rec.Code)
	})

	// ④ 媒体路径三个来源全无效：401 并清 cookie。
	t.Run("AllInvalidClearsCookie", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/api/proxy/image/abc?token=bad-query", nil)
		req.Header.Set("Authorization", "Bearer bad-header")
		req.AddCookie(&http.Cookie{Name: gh.AuthCookieName, Value: "stale-cookie"})
		mockAuth.EXPECT().ValidateToken("bad-header").Return(false, nil)
		mockAuth.EXPECT().ValidateToken("stale-cookie").Return(false, nil)
		mockAuth.EXPECT().ValidateToken("bad-query").Return(false, nil)

		rec := call(req)
		require.Equal(t, http.StatusUnauthorized, rec.Code)
		var cleared *http.Cookie
		for _, cookie := range rec.Result().Cookies() {
			if cookie.Name == gh.AuthCookieName {
				cleared = cookie
			}
		}
		require.NotNil(t, cleared)
		require.Equal(t, -1, cleared.MaxAge)
	})

	// ⑤ 非媒体路径：query token 即使有效也不认（header/cookie 都缺 → 401）。
	t.Run("QueryTokenIgnoredOutsideMedia", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/api/entries?token=query-token", nil)
		rec := call(req)
		require.Equal(t, http.StatusUnauthorized, rec.Code)
	})

	// ⑥ ValidateToken 报错等价于无效：继续回退下一个来源。
	t.Run("ValidateErrorFallsBackToNext", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/api/proxy/image/abc?token=query-token", nil)
		req.AddCookie(&http.Cookie{Name: gh.AuthCookieName, Value: "stale-cookie"})
		mockAuth.EXPECT().ValidateToken("stale-cookie").Return(false, errors.New("boom"))
		mockAuth.EXPECT().ValidateToken("query-token").Return(true, nil)

		rec := call(req)
		require.Equal(t, http.StatusOK, rec.Code)
	})
}

func TestRequestLoggerMiddleware_StatusBranches(t *testing.T) {
	e := echo.New()
	mw := gh.RequestLoggerMiddleware()

	tests := []struct {
		name       string
		statusCode int
	}{
		{name: "ok", statusCode: http.StatusOK},
		{name: "client_error", statusCode: http.StatusBadRequest},
		{name: "server_error", statusCode: http.StatusInternalServerError},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodGet, "/", nil)
			rec := httptest.NewRecorder()
			c := e.NewContext(req, rec)

			handler := func(c echo.Context) error {
				return c.JSON(tc.statusCode, map[string]string{"status": "ok"})
			}

			err := mw(handler)(c)
			require.NoError(t, err)
			require.Equal(t, tc.statusCode, rec.Code)
		})
	}
}

// TestIsPluginUIAssetPath 插件界面资源的认证豁免只覆盖 ui 子树（56-24）：
// iframe 是 opaque origin，带不上 cookie，不放行则插件自己的 bridge.js 一律 401。
func TestIsPluginUIAssetPath(t *testing.T) {
	tests := []struct {
		path string
		want bool
	}{
		{"/api/plugins/annotate/ui/index.html", true},
		{"/api/plugins/annotate/ui/bridge.js", true},
		{"/api/plugins/annotate/ui", true},
		{"/api/plugins/annotate/ui/", true},
		// 其余插件接口照旧要登录
		{"/api/plugins/annotate/settings", false},
		{"/api/plugins/annotate/actions/notify/invoke", false},
		{"/api/plugins/annotate/data/annotations", false},
		{"/api/plugins/contributions", false},
		{"/api/plugins/ui/x", false},         // 缺插件 id
		{"/api/plugins/a/b/ui/x", false},     // id 里带斜杠
		{"/api/plugins/annotate/uix", false}, // 前缀像但不相邻
	}
	for _, tc := range tests {
		require.Equalf(t, tc.want, gh.IsPluginUIAssetPath(tc.path), "path=%s", tc.path)
	}
}

// TestJWTAuthMiddleware_PluginDataToken 插件进程用自己的 token 读写自己的 data（56-32 单库）：
// 只放行 /api/plugins/<自己>/data/*，换别人的 id 一律 401。
func TestJWTAuthMiddleware_PluginDataToken(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	resolver := func(token string) (string, bool) {
		if token == "good-token-123456" {
			return "annotate", true
		}
		return "", false
	}
	middleware := gh.JWTAuthMiddleware(mock.NewMockAuthService(ctrl), gh.WithPluginDataTokens(resolver))

	e := echo.New()
	handler := func(c echo.Context) error { return c.String(http.StatusOK, "ok") }

	call := func(path, token string) int {
		req := httptest.NewRequest(http.MethodGet, path, nil)
		if token != "" {
			req.Header.Set("X-Krss-Plugin-Token", token)
		}
		rec := httptest.NewRecorder()
		require.NoError(t, middleware(handler)(e.NewContext(req, rec)))
		return rec.Code
	}

	require.Equal(t, http.StatusOK, call("/api/plugins/annotate/data/annotations/x", "good-token-123456"), "自己的 data 放行")
	require.Equal(t, http.StatusUnauthorized, call("/api/plugins/bark/data/annotations/x", "good-token-123456"), "别人的 data 不许碰")
	require.Equal(t, http.StatusUnauthorized, call("/api/plugins/annotate/data/annotations/x", "bad-token"), "假 token 401")
	require.Equal(t, http.StatusUnauthorized, call("/api/plugins/annotate/data/annotations/x", ""), "没 token 也不许")
	require.Equal(t, http.StatusUnauthorized, call("/api/plugins/annotate/settings", "good-token-123456"), "非 data 路径 token 无效，要登录")

	// 宿主代抓 /net：只放行自己的 /net；跨插件、/net/audit 审计、其它路由都不认插件 token。
	require.Equal(t, http.StatusOK, call("/api/plugins/annotate/net", "good-token-123456"), "自己的 /net 放行")
	require.Equal(t, http.StatusUnauthorized, call("/api/plugins/bark/net", "good-token-123456"), "别人的 /net 不许碰")
	require.Equal(t, http.StatusUnauthorized, call("/api/plugins/annotate/net/audit", "good-token-123456"), "/net/audit 是登录态路由，插件 token 不认")
	require.Equal(t, http.StatusUnauthorized, call("/api/entries", "good-token-123456"), "非插件路由不认插件 token")

	// 通用宿主数据 / 凭证 / 写 API / 主题库：放行自己的 /host/{feeds,folders,filters,entries,credentials,themes}
	// 及其子路径（写操作走子路径）；未知首段仍要登录或 401。
	for _, ep := range []string{"feeds", "folders", "filters", "entries", "stats", "entry-ids", "credentials", "themes", "invoke", "semantic-search", "embedding-status", "tags", "recommend-preferences"} {
		path := "/api/plugins/annotate/host/" + ep
		require.Equal(t, http.StatusOK, call(path, "good-token-123456"), "自己的 host/%s 放行", ep)
		require.Equal(t, http.StatusUnauthorized, call("/api/plugins/bark/host/"+ep, "good-token-123456"), "别人的 host/%s 不许碰", ep)
	}
	require.Equal(t, http.StatusOK, call("/api/plugins/annotate/host/feeds/extra", "good-token-123456"), "host 写子路径过中间件（service/handler 再门禁）")
	require.Equal(t, http.StatusUnauthorized, call("/api/plugins/annotate/host/other", "good-token-123456"), "未知 host 端点不认插件 token")
	require.Equal(t, http.StatusUnauthorized, call("/api/plugins/annotate/host", "good-token-123456"), "缺少端点不认插件 token")
}

func TestRedactLogPath(t *testing.T) {
	cases := map[string]string{
		"/api/plugin-login-verify/secret-token":                 "/api/plugin-login-verify/***",
		"/api/plugin-login-verify/secret-token/account/unhuman": "/api/plugin-login-verify/***",
		"/api/plugin-login-verify/":                             "/api/plugin-login-verify/",
		"/api/plugin-login-verify":                              "/api/plugin-login-verify",
		"/api/plugins":                                          "/api/plugins",
	}
	for in, want := range cases {
		if got := gh.RedactLogPath(in); got != want {
			t.Fatalf("redactLogPath(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestJWTAuthMiddleware_PluginAPIPassThrough(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockAuth := mock.NewMockAuthService(ctrl)

	called := 0
	mw := gh.JWTAuthMiddleware(mockAuth, gh.WithPluginAPIHTTP(
		func(path string) bool { return path == "/api/greader.php/accounts/ClientLogin" },
		func(c echo.Context) (bool, error) {
			called++
			return true, c.String(http.StatusOK, "plugin-api")
		},
	))
	e := echo.New()
	rec := httptest.NewRecorder()
	c := e.NewContext(httptest.NewRequest(http.MethodPost, "/api/greader.php/accounts/ClientLogin", nil), rec)
	err := mw(func(c echo.Context) error { return c.String(http.StatusTeapot, "next") })(c)
	require.NoError(t, err)
	require.Equal(t, 1, called)
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, "plugin-api", rec.Body.String())

	// 未匹配的 /api 路径仍要求登录态（mockAuth 无 EXPECT，未被调用即 401）
	rec = httptest.NewRecorder()
	c = e.NewContext(httptest.NewRequest(http.MethodGet, "/api/feeds", nil), rec)
	err = mw(func(c echo.Context) error { return c.String(http.StatusOK, "next") })(c)
	require.NoError(t, err)
	require.Equal(t, http.StatusUnauthorized, rec.Code)
	require.Equal(t, 1, called)
}
