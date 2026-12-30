package handler_test

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/labstack/echo/v4"
	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/handler"
	"krss/backend/internal/repository"
	"krss/backend/internal/service"
)

// fakePluginRepo 最小 PluginRepository：市场清单只需要 List（无记录即可）。
type fakePluginRepo struct{ states []repository.PluginState }

func (f *fakePluginRepo) List(context.Context) ([]repository.PluginState, error) {
	return f.states, nil
}
func (f *fakePluginRepo) Upsert(context.Context, string, bool) error { return nil }
func (f *fakePluginRepo) Delete(context.Context, string) error       { return nil }

const handlerRegistryJSON = `{"version":1,"plugins":[
 {"id":"bark","name":"Bark 推送","description":"推送到手机","version":"1.1.0",
  "platforms":{"darwin-arm64":{"url":"https://example.com/bark.zip","sha256":"abc"}}},
 {"id":"rsshub","name":"RSSHub","description":"实例适配","version":"1.0.0","platforms":{}}
]}`

func newMarketServer(t *testing.T) *echo.Echo {
	t.Helper()
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(handlerRegistryJSON))
	}))
	t.Cleanup(ts.Close)
	registry := plugin.NewRegistry()
	svc := service.NewPluginService(registry, &fakePluginRepo{}, nil, service.WithPluginMarket(ts.URL, ts.Client()), service.WithPluginTopic("off"))
	e := echo.New()
	handler.NewPluginHandler(svc).RegisterRoutes(e.Group("/api"))
	return e
}

// handlerPlatformKey 与 build.sh 的平台命名一致；handler_test 包内自备（service 同名函数不导出）。
func handlerPlatformKey() string { return runtime.GOOS + "-" + runtime.GOARCH }

// buildHandlerPluginZip 造一个可安装的最小插件包（entrypoint 起不来无所谓：安装本身不依赖它跑起来）。
func buildHandlerPluginZip(t *testing.T, id, version string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	manifest := fmt.Sprintf(
		`{"id":%q,"name":"Bark 推送","version":%q,"transport":"http","entrypoint":"./%s","autostart":false}`,
		id, version, id)
	w, err := zw.Create("plugin.json")
	require.NoError(t, err)
	_, err = w.Write([]byte(manifest))
	require.NoError(t, err)
	w, err = zw.Create(id)
	require.NoError(t, err)
	_, err = w.Write([]byte("#!/bin/sh\nexit 1\n"))
	require.NoError(t, err)
	require.NoError(t, zw.Close())
	return buf.Bytes()
}

// handlerShortTempDir 短路径临时目录：Unix socket 路径有 104 字节上限（macOS）。
func handlerShortTempDir(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("", "krss-handler-plugins-*")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	return dir
}

// newInstallableMarketServer 起一个「真宿主 + 真插件包」的市场服务：install 能真正落盘，才能验证 201。
func newInstallableMarketServer(t *testing.T) *echo.Echo {
	t.Helper()
	pkg := buildHandlerPluginZip(t, "bark", "1.1.0")
	sum := sha256.Sum256(pkg)
	var ts *httptest.Server
	ts = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/pkg.zip" {
			_, _ = w.Write(pkg)
			return
		}
		platform := map[string]any{"url": ts.URL + "/pkg.zip", "sha256": hex.EncodeToString(sum[:]), "size": len(pkg)}
		entry := map[string]any{
			"id": "bark", "name": "Bark 推送", "description": "推送到手机", "version": "1.1.0",
			"platforms": map[string]any{handlerPlatformKey(): platform},
		}
		body, err := json.Marshal(map[string]any{"version": 1, "plugins": []any{entry}})
		require.NoError(t, err)
		_, _ = w.Write(body)
	}))
	t.Cleanup(ts.Close)

	registry := plugin.NewRegistry()
	pluginsDir := handlerShortTempDir(t)
	host := service.NewPluginHost(registry, &fakePluginRepo{}, pluginsDir,
		service.WithPluginReadyTimeout(2*time.Second),
		service.WithPluginBackoff(10*time.Millisecond, 50*time.Millisecond),
		service.WithPluginStopGrace(50*time.Millisecond),
	)
	t.Cleanup(host.Stop)
	svc := service.NewPluginService(registry, &fakePluginRepo{}, nil,
		service.WithPluginHost(host),
		service.WithPluginMarket(ts.URL+"/registry.json", ts.Client()),
		service.WithPluginTopic("off"),
	)
	e := echo.New()
	handler.NewPluginHandler(svc).RegisterRoutes(e.Group("/api"))
	return e
}

func doGET(t *testing.T, e *echo.Echo, path string) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(http.MethodGet, path, nil)
	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	return rec
}

func doPOSTJSON(t *testing.T, e *echo.Echo, path, body string) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(http.MethodPost, path, strings.NewReader(body))
	req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	return rec
}

func TestPluginMarketHandler_List(t *testing.T) {
	e := newMarketServer(t)
	rec := doGET(t, e, "/api/plugins/market")
	require.Equal(t, http.StatusOK, rec.Code)
	var body struct {
		Plugins []service.MarketItem `json:"plugins"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &body))
	require.Len(t, body.Plugins, 2, "两个市场插件")
	require.Equal(t, "bark", body.Plugins[0].ID)
	require.False(t, body.Plugins[0].Installed)
}

func TestPluginMarketHandler_Search(t *testing.T) {
	e := newMarketServer(t)
	rec := doGET(t, e, "/api/plugins/market/search?q=bark")
	require.Equal(t, http.StatusOK, rec.Code)
	var body struct {
		Plugins []service.MarketItem `json:"plugins"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &body))
	require.Len(t, body.Plugins, 1)
	require.Equal(t, "bark", body.Plugins[0].ID)
}

// TestPluginMarketHandler_Install_Success 安装成功：201，响应是最新插件目录清单且含新装插件。
func TestPluginMarketHandler_Install_Success(t *testing.T) {
	e := newInstallableMarketServer(t)
	rec := doPOSTJSON(t, e, "/api/plugins/market/install", `{"id":"bark","version":""}`)
	require.Equal(t, http.StatusCreated, rec.Code, "body=%s", rec.Body.String())

	var body struct {
		Plugins []struct {
			ID      string `json:"id"`
			Version string `json:"version"`
		} `json:"plugins"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &body))
	found := false
	for _, p := range body.Plugins {
		if p.ID == "bark" {
			found = true
			require.Equal(t, "1.1.0", p.Version)
		}
	}
	require.True(t, found, "201 响应应包含新装插件 bark")
}

// TestPluginMarketHandler_Install_NotFound 市场里没有该插件 → 404。
func TestPluginMarketHandler_Install_NotFound(t *testing.T) {
	e := newMarketServer(t)
	rec := doPOSTJSON(t, e, "/api/plugins/market/install", `{"id":"nope"}`)
	require.Equal(t, http.StatusNotFound, rec.Code, "body=%s", rec.Body.String())
}

// TestPluginMarketHandler_Install_MissingID 缺 id → 400（参数校验在 service 之前）。
func TestPluginMarketHandler_Install_MissingID(t *testing.T) {
	e := newMarketServer(t)
	rec := doPOSTJSON(t, e, "/api/plugins/market/install", `{"version":""}`)
	require.Equal(t, http.StatusBadRequest, rec.Code, "body=%s", rec.Body.String())
}
