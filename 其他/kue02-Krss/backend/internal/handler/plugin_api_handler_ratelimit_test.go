package handler

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/labstack/echo/v4"
	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

type apiRateStub struct {
	service.PluginService
}

func (s *apiRateStub) MatchAPIRoute(path string) (service.PluginAPIRouteMatch, bool) {
	return service.PluginAPIRouteMatch{PluginID: "api-ext", Prefix: "/reader"}, true
}

func (s *apiRateStub) ServeAPI(context.Context, string, plugin.APIHTTPRequest) (plugin.APIHTTPResponse, error) {
	return plugin.APIHTTPResponse{Status: http.StatusOK, Body: []byte("OK")}, nil
}

func TestPluginAPIHandler_RateLimitUsesClockAndRetryAfter(t *testing.T) {
	now := time.Unix(1700000000, 0)
	h := NewPluginHandler(&apiRateStub{})
	h.apiLimiter = newPluginAPIRateLimiterWithClock(func() time.Time { return now })
	e := echo.New()

	send := func() (int, string) {
		req := httptest.NewRequest(http.MethodGet, "/reader/", nil)
		req.RemoteAddr = "192.0.2.10:12345"
		c := e.NewContext(req, httptest.NewRecorder())
		handled, err := h.ServeAPIHTTP(c)
		require.True(t, handled)
		require.NoError(t, err)
		return c.Response().Status, c.Response().Header().Get("Retry-After")
	}

	for i := 0; i < pluginAPIRateLimitBurst; i++ {
		code, _ := send()
		require.Equal(t, http.StatusOK, code, "request %d", i+1)
	}
	code, retryAfter := send()
	require.Equal(t, http.StatusTooManyRequests, code)
	require.Equal(t, "1", retryAfter)

	// 预算是每秒 20 次：过 1 秒仅补充 20 次，第 21 次再次 429。
	now = now.Add(time.Second)
	for i := 0; i < 20; i++ {
		code, _ := send()
		require.Equal(t, http.StatusOK, code, "refill request %d", i+1)
	}
	code, retryAfter = send()
	require.Equal(t, http.StatusTooManyRequests, code)
	require.Equal(t, "1", retryAfter)

	// 超过一个完整窗口后桶回满。
	now = now.Add(2 * time.Minute)
	code, _ = send()
	require.Equal(t, http.StatusOK, code)
}
