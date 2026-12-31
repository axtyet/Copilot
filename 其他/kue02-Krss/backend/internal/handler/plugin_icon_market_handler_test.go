package handler_test

import (
	"crypto/tls"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"testing"

	"github.com/labstack/echo/v4"
	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/handler"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

// 发现页市场图标：registry 条目带 iconUrl，后端代理拉取缓存，/api/plugins/market/icon/:id 返回图片字节。
func TestPluginMarketHandler_MarketIcon(t *testing.T) {
	svg := []byte(`<svg xmlns="http://www.w3.org/2000/svg"><rect width="8" height="8"/></svg>`)
	iconHits := 0
	iconTS := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		iconHits++
		w.Header().Set("Content-Type", "image/svg+xml")
		_, _ = w.Write(svg)
	}))
	defer iconTS.Close()

	registryJSON := `{"version":1,"plugins":[
 {"id":"bark","name":"Bark 推送","version":"1.1.0","iconUrl":` + jsonString(iconTS.URL+"/icon.svg") + `,"platforms":{}},
 {"id":"rsshub","name":"RSSHub","version":"1.0.0","platforms":{}}
]}`
	regTS := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(registryJSON))
	}))
	defer regTS.Close()

	// 测试用宽松 TLS 客户端（同时信任 registry 与图标两个本地证书）；注入后跳过 SSRF 守卫。
	insecure := &http.Client{Transport: &http.Transport{TLSClientConfig: &tls.Config{InsecureSkipVerify: true}}}
	registry := plugin.NewRegistry()
	svc := service.NewPluginService(registry, &fakePluginRepo{}, nil,
		service.WithPluginMarket(regTS.URL, insecure),
		service.WithPluginTopic("off"),
	)
	e := echo.New()
	handler.NewPluginHandler(svc).RegisterRoutes(e.Group("/api"))

	// 清单响应里带 iconUrl 原始地址。
	rec := doGET(t, e, "/api/plugins/market")
	require.Equal(t, http.StatusOK, rec.Code)
	var list struct {
		Plugins []struct {
			ID      string `json:"id"`
			IconURL string `json:"iconUrl"`
		} `json:"plugins"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &list))
	require.Len(t, list.Plugins, 2, "两个市场插件")
	barkIndex := -1
	for i, item := range list.Plugins {
		if item.ID == "bark" {
			barkIndex = i
		}
	}
	require.NotEqual(t, -1, barkIndex)
	require.Equal(t, iconTS.URL+"/icon.svg", list.Plugins[barkIndex].IconURL)

	// 有 iconUrl：代理返回 SVG 字节与安全头。
	rec = doGET(t, e, "/api/plugins/market/icon/bark")
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.Contains(t, rec.Header().Get("Content-Type"), "image/svg+xml")
	require.Contains(t, rec.Body.String(), "<rect")
	require.Equal(t, "nosniff", rec.Header().Get("X-Content-Type-Options"))
	require.Contains(t, rec.Header().Get("Content-Security-Policy"), "default-src 'none'")

	// 第二次命中缓存，不回源图标服务。
	rec = doGET(t, e, "/api/plugins/market/icon/bark")
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, 1, iconHits)

	// 未声明 iconUrl / 条目不存在 → 404。
	for _, id := range []string{"rsshub", "nope"} {
		rec = doGET(t, e, "/api/plugins/market/icon/"+id)
		require.Equal(t, http.StatusNotFound, rec.Code, id)
	}
}

// 已安装插件 manifest.icon 为外部 https 网址时，宿主代理拉取并公开服务；失败回 404。
func TestPluginIconHandler_ExternalIcon(t *testing.T) {
	svg := []byte(`<svg xmlns="http://www.w3.org/2000/svg"><circle/></svg>`)
	iconTS := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "image/svg+xml")
		_, _ = w.Write(svg)
	}))
	defer iconTS.Close()

	pluginsDir := t.TempDir()
	write := func(id, manifest string) {
		dir := filepath.Join(pluginsDir, id)
		require.NoError(t, os.MkdirAll(dir, 0o755))
		require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.json"), []byte(manifest), 0o644))
	}
	write("ext-pack", `{"id":"ext-pack","name":"外部图标","version":"0.1.0","transport":"http","entrypoint":"./bin","icon":`+jsonString(iconTS.URL+"/icon.svg")+`}`)
	write("bad-scheme-pack", `{"id":"bad-scheme-pack","name":"http 图标","version":"0.1.0","transport":"http","entrypoint":"./bin","icon":"http://example.com/icon.svg"}`)

	db := testutil.NewTestDB(t)
	registry := plugin.NewRegistry()
	host := service.NewPluginHost(registry, repository.NewPluginRepository(db), pluginsDir)
	t.Cleanup(host.Stop)
	// 注入测试客户端：绕过 SSRF 守卫（iconTS 监听回环），与市场安装链路同一取舍。
	svc := service.NewPluginService(registry, repository.NewPluginRepository(db), repository.NewSettingsRepository(db),
		service.WithPluginHost(host),
		service.WithPluginMarket("", iconTS.Client()),
	)
	e := echo.New()
	handler.NewPluginHandler(svc).RegisterPublicRoutes(e.Group("/api"))

	rec := doGET(t, e, "/api/plugin-icons/ext-pack")
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.Contains(t, rec.Header().Get("Content-Type"), "image/svg+xml")
	require.Contains(t, rec.Body.String(), "<circle")

	// 非法 scheme 图标 ⇒ 404，前端回落默认图标。
	rec = doGET(t, e, "/api/plugin-icons/bad-scheme-pack")
	require.Equal(t, http.StatusNotFound, rec.Code)
}

func jsonString(s string) string {
	b, _ := json.Marshal(s)
	return string(b)
}

// 第三方 / 导入插件包成员图标：带 source 参数按该来源 registry 的图标返回，
// 不传 source 仍走顶层市场（旧路径 / 官方条目完全不变），并解决同 id 撞图。
func TestPluginMarketHandler_MarketIconFromSource(t *testing.T) {
	officialSVG := `<svg xmlns="http://www.w3.org/2000/svg"><rect id="official" width="8" height="8"/></svg>`
	thirdSVG := `<svg xmlns="http://www.w3.org/2000/svg"><circle id="third" r="4"/></svg>`
	iconTS := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "image/svg+xml")
		if r.URL.Path == "/third.svg" {
			_, _ = w.Write([]byte(thirdSVG))
			return
		}
		_, _ = w.Write([]byte(officialSVG))
	}))
	defer iconTS.Close()

	regTS := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"version":1,"plugins":[
 {"id":"shared","name":"官方同名","version":"1.0.0","iconUrl":` + jsonString(iconTS.URL+"/official.svg") + `,"platforms":{}},
 {"id":"bark","name":"Bark","version":"1.0.0","iconUrl":` + jsonString(iconTS.URL+"/official.svg") + `,"platforms":{}}
]}`))
	}))
	defer regTS.Close()
	thirdRegTS := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"version":1,"plugins":[
 {"id":"shared","name":"第三方同名","version":"1.0.0","iconUrl":` + jsonString(iconTS.URL+"/third.svg") + `,"platforms":{}},
 {"id":"third-only","name":"第三方独有","version":"1.0.0","iconUrl":` + jsonString(iconTS.URL+"/third.svg") + `,"platforms":{}}
]}`))
	}))
	defer thirdRegTS.Close()

	insecure := &http.Client{Transport: &http.Transport{TLSClientConfig: &tls.Config{InsecureSkipVerify: true}}}
	svc := service.NewPluginService(plugin.NewRegistry(), &fakePluginRepo{}, nil,
		service.WithPluginMarket(regTS.URL, insecure),
		service.WithPluginTopic("off"),
	)
	e := echo.New()
	handler.NewPluginHandler(svc).RegisterRoutes(e.Group("/api"))

	// 不传 source：旧路径照旧返回顶层市场图标。
	rec := doGET(t, e, "/api/plugins/market/icon/shared")
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), "official")
	require.NotContains(t, rec.Body.String(), "third")

	// 带 source：同 id 返回第三方来源自己的图标，不显示官方图标。
	rec = doGET(t, e, "/api/plugins/market/icon/shared?source="+url.QueryEscape(thirdRegTS.URL))
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.Contains(t, rec.Body.String(), "third")
	require.NotContains(t, rec.Body.String(), "official")

	// 不在顶层清单、只在第三方来源的成员也能取到图标；无 source 仍 404。
	rec = doGET(t, e, "/api/plugins/market/icon/third-only")
	require.Equal(t, http.StatusNotFound, rec.Code)
	rec = doGET(t, e, "/api/plugins/market/icon/third-only?source="+url.QueryEscape(thirdRegTS.URL))
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.Contains(t, rec.Body.String(), "third")
}
