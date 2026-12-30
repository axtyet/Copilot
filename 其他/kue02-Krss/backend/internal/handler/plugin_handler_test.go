package handler_test

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"github.com/labstack/echo/v4"
	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/handler"
	"krss/backend/internal/service"
	"krss/backend/internal/service/mock"
)

// newPluginTestContext 起一个带 JSON body 的 echo 上下文（自包含，不改既有测试文件）。
func newPluginTestContext(method, target string, body interface{}, paramNames ...string) (echo.Context, *httptest.ResponseRecorder) {
	var reader *bytes.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			panic(err)
		}
		reader = bytes.NewReader(raw)
	} else {
		reader = bytes.NewReader(nil)
	}
	req := httptest.NewRequest(method, target, reader)
	req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
	rec := httptest.NewRecorder()
	e := echo.New()
	c := e.NewContext(req, rec)
	if len(paramNames) > 0 {
		c.SetParamNames(paramNames...)
	}
	return c, rec
}

func demoCatalog() []plugin.CatalogItem {
	return []plugin.CatalogItem{{
		Meta:    plugin.Meta{ID: "demo", Name: "Demo", Description: "样板", Version: "1.0.0", Builtin: true},
		Enabled: true,
		Actions: []plugin.ActionMeta{{
			PluginID: "demo", PluginName: "Demo", ActionID: "log", Label: "写一条调试日志（demo）", Enabled: true,
			Fields: []plugin.Field{{Key: "note", Label: "附带一句话（可选）", Type: "text"}},
		}},
	}}
}

// TestPluginHandler_List 清单接口：200 且插件/动作元数据在位。
func TestPluginHandler_List(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().Catalog(gomock.Any()).Return(demoCatalog(), nil)

	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodGet, "/api/plugins", nil)
	require.NoError(t, h.List(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var resp struct {
		Plugins []struct {
			ID      string `json:"id"`
			Enabled bool   `json:"enabled"`
			Actions []struct {
				PluginID string `json:"pluginId"`
				ActionID string `json:"actionId"`
				Label    string `json:"label"`
				Enabled  bool   `json:"enabled"`
			} `json:"actions"`
		} `json:"plugins"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	require.Len(t, resp.Plugins, 1)
	require.Equal(t, "demo", resp.Plugins[0].ID)
	require.True(t, resp.Plugins[0].Enabled)
	require.Len(t, resp.Plugins[0].Actions, 1)
	require.Equal(t, "demo", resp.Plugins[0].Actions[0].PluginID)
	require.Equal(t, "log", resp.Plugins[0].Actions[0].ActionID)
	require.True(t, resp.Plugins[0].Actions[0].Enabled)
}

// TestPluginHandler_ListCarriesBadges 通用角标声明必须随 /api/plugins 出参下发，
// 否则设置页统一列表与订阅头像解析不到插件徽标的标签/图标（宿主只存命中 id 列表）。
func TestPluginHandler_ListCarriesBadges(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().Catalog(gomock.Any()).Return([]plugin.CatalogItem{{
		Meta: plugin.Meta{
			ID:      "gh",
			Name:    "GitHub",
			Version: "1.0.0",
			Badges: []plugin.FeedBadgeSpec{{
				ID:          "repo",
				Label:       "GitHub 仓库",
				Description: "来自 GitHub 的仓库徽标",
				Icon:        "badges/repo.svg",
			}},
		},
	}}, nil)

	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodGet, "/api/plugins", nil)
	require.NoError(t, h.List(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var resp struct {
		Plugins []struct {
			Badges []struct {
				ID          string `json:"id"`
				Label       string `json:"label"`
				Description string `json:"description"`
				Icon        string `json:"icon"`
			} `json:"badges"`
		} `json:"plugins"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	require.Len(t, resp.Plugins, 1)
	require.Len(t, resp.Plugins[0].Badges, 1)
	require.Equal(t, "repo", resp.Plugins[0].Badges[0].ID)
	require.Equal(t, "GitHub 仓库", resp.Plugins[0].Badges[0].Label)
	require.Equal(t, "来自 GitHub 的仓库徽标", resp.Plugins[0].Badges[0].Description)
	require.Equal(t, "badges/repo.svg", resp.Plugins[0].Badges[0].Icon)
}

func TestPluginHandler_ListIncludesRequirementsAndCompatibility(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	items := []plugin.CatalogItem{{
		Meta: plugin.Meta{
			ID:             "future",
			Name:           "Future",
			Version:        "1.0.0",
			SDKVersion:     "0.2.0",
			MinHostVersion: "99.99.99",
		},
		Enabled: true,
	}}
	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().Catalog(gomock.Any()).Return(items, nil)

	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodGet, "/api/plugins", nil)
	require.NoError(t, h.List(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var resp struct {
		Plugins []struct {
			SDKVersion     string                      `json:"sdkVersion"`
			MinHostVersion string                      `json:"minHostVersion"`
			Compatibility  service.PluginCompatibility `json:"compatibility"`
		} `json:"plugins"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	require.Len(t, resp.Plugins, 1)
	require.Equal(t, "0.2.0", resp.Plugins[0].SDKVersion)
	require.Equal(t, "99.99.99", resp.Plugins[0].MinHostVersion)
	require.False(t, resp.Plugins[0].Compatibility.Compatible)
	require.Len(t, resp.Plugins[0].Compatibility.Issues, 2)
	require.Equal(t, service.PluginCompatSDKMinor, resp.Plugins[0].Compatibility.Issues[0].Code)
	require.Equal(t, service.PluginCompatHostTooOld, resp.Plugins[0].Compatibility.Issues[1].Code)
}

type pluginSizeStubService struct {
	*mock.MockPluginService
	sizes map[string]int64
}

func (s pluginSizeStubService) PluginSizeBytes(id string) int64 { return s.sizes[id] }

func TestPluginHandler_ListIncludesExternalPluginSize(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	items := []plugin.CatalogItem{
		{Meta: plugin.Meta{ID: "builtin", Name: "Builtin", Builtin: true}, Enabled: true},
		{Meta: plugin.Meta{ID: "ext", Name: "Ext", Builtin: false}, Enabled: true},
	}
	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().Catalog(gomock.Any()).Return(items, nil)

	// 只给真实现补 PluginSizeBytes；内置插件即便目录存在也不走大小统计。
	h := handler.NewPluginHandler(pluginSizeStubService{
		MockPluginService: svc,
		sizes:             map[string]int64{"ext": 25320497, "builtin": 999},
	})
	c, rec := newPluginTestContext(http.MethodGet, "/api/plugins", nil)
	require.NoError(t, h.List(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var resp struct {
		Plugins []struct {
			ID   string `json:"id"`
			Size int64  `json:"size"`
		} `json:"plugins"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	require.Len(t, resp.Plugins, 2)
	require.Zero(t, resp.Plugins[0].Size)
	require.Equal(t, int64(25320497), resp.Plugins[1].Size)
}

// TestPluginHandler_List_CarriesSettings 目录项必须带出 settings（契约 v2 §3.2）：
// 之前手写投影漏了 Settings 字段，前端拿不到 schema 就 fallback legacy。
func TestPluginHandler_List_CarriesSettings(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	items := demoCatalog()
	items[0].Settings = &plugin.SettingsSchema{
		Version: 1,
		Groups: []plugin.SchemaGroup{
			{ID: "connection", Fields: []plugin.SchemaField{{Type: "text", Key: "base_url"}}},
			{ID: "interactive", Actions: []plugin.SchemaAction{{ID: "apply", Label: "换到该实例"}}},
		},
	}
	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().Catalog(gomock.Any()).Return(items, nil)

	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodGet, "/api/plugins", nil)
	require.NoError(t, h.List(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var resp struct {
		Plugins []struct {
			ID       string `json:"id"`
			Settings *struct {
				Version int `json:"version"`
				Groups  []struct {
					ID string `json:"id"`
				} `json:"groups"`
			} `json:"settings"`
		} `json:"plugins"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	require.Len(t, resp.Plugins, 1)
	require.NotNil(t, resp.Plugins[0].Settings, "目录项必须带 settings")
	require.Len(t, resp.Plugins[0].Settings.Groups, 2)
	require.Equal(t, "connection", resp.Plugins[0].Settings.Groups[0].ID)
	require.Equal(t, "interactive", resp.Plugins[0].Settings.Groups[1].ID)
}

// TestPluginHandler_SetEnabled 启停：把 enabled=false 带给 service，回包反映新状态。
func TestPluginHandler_SetEnabled(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	disabled := demoCatalog()
	disabled[0].Enabled = false

	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().SetEnabled(gomock.Any(), "demo", false).Return(disabled, nil)

	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodPatch, "/api/plugins/demo", map[string]bool{"enabled": false}, "id")
	c.SetParamValues("demo")
	require.NoError(t, h.SetEnabled(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), `"enabled":false`)
}

// TestPluginHandler_SetEnabled_NotFound 插件不存在 → 404（不是 500）。
func TestPluginHandler_SetEnabled_NotFound(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().SetEnabled(gomock.Any(), "ghost", true).Return(nil, service.ErrPluginNotFound)

	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodPatch, "/api/plugins/ghost", map[string]bool{"enabled": true}, "id")
	c.SetParamValues("ghost")
	require.NoError(t, h.SetEnabled(c))
	require.Equal(t, http.StatusNotFound, rec.Code)
}

// TestPluginHandler_GetSettings 读设置：secret 字段出接口是掩码。
func TestPluginHandler_GetSettings(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().GetSettings(gomock.Any(), "bark").Return(
		service.PluginSettingsResult{Values: map[string]string{"url": service.PluginMaskedValue}}, nil)

	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodGet, "/api/plugins/bark/settings", nil, "id")
	c.SetParamValues("bark")
	require.NoError(t, h.GetSettings(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var resp struct {
		Values map[string]string `json:"values"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	require.Equal(t, service.PluginMaskedValue, resp.Values["url"])
}

// TestPluginHandler_PutSettings 写设置：values 原样交给 service，回包仍是掩码。
func TestPluginHandler_PutSettings(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().PutSettings(gomock.Any(), "bark", map[string]string{"url": "https://api.day.app/NEW"}).
		Return(service.PluginSettingsResult{Values: map[string]string{"url": service.PluginMaskedValue}}, nil)

	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodPut, "/api/plugins/bark/settings",
		map[string]map[string]string{"values": {"url": "https://api.day.app/NEW"}}, "id")
	c.SetParamValues("bark")
	require.NoError(t, h.PutSettings(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), "••••••••")
}

// TestPluginHandler_TestAction 动作测试：成功 200；插件不存在 404；没配地址 400；真投递失败 502 且带原因。
func TestPluginHandler_TestAction(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().TestAction(gomock.Any(), "bark", "notify").Return(nil)
	svc.EXPECT().TestAction(gomock.Any(), "ghost", "notify").Return(service.ErrPluginNotFound)
	svc.EXPECT().TestAction(gomock.Any(), "bark", "notify").Return(service.ErrInvalid)
	svc.EXPECT().TestAction(gomock.Any(), "bark", "notify").
		Return(errors.New("先填全局推送地址再测试（HTTP 500，目标 api.day.app）"))

	h := handler.NewPluginHandler(svc)

	c, rec := newPluginTestContext(http.MethodPost, "/api/plugins/bark/actions/notify/test", nil, "id", "actionId")
	c.SetParamValues("bark", "notify")
	require.NoError(t, h.TestAction(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), `"status":200`)

	c2, rec2 := newPluginTestContext(http.MethodPost, "/api/plugins/ghost/actions/notify/test", nil, "id", "actionId")
	c2.SetParamValues("ghost", "notify")
	require.NoError(t, h.TestAction(c2))
	require.Equal(t, http.StatusNotFound, rec2.Code)

	// 没配地址 / 动作不可测 → 400（前端据此提示「先填地址」）
	c3, rec3 := newPluginTestContext(http.MethodPost, "/api/plugins/bark/actions/notify/test", nil, "id", "actionId")
	c3.SetParamValues("bark", "notify")
	require.NoError(t, h.TestAction(c3))
	require.Equal(t, http.StatusBadRequest, rec3.Code)

	// 真投递失败 → 502 + 插件给的原因（不能只回 internal error，用户要知道为什么没发出去）
	c4, rec4 := newPluginTestContext(http.MethodPost, "/api/plugins/bark/actions/notify/test", nil, "id", "actionId")
	c4.SetParamValues("bark", "notify")
	require.NoError(t, h.TestAction(c4))
	require.Equal(t, http.StatusBadGateway, rec4.Code)
	var body struct {
		Error string `json:"error"`
	}
	require.NoError(t, json.Unmarshal(rec4.Body.Bytes(), &body))
	require.Contains(t, body.Error, "api.day.app")
}

// TestPluginHandler_Rescan 重新扫描：与 List 同一份 Catalog。
func TestPluginHandler_Rescan(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().Catalog(gomock.Any()).Return(demoCatalog(), nil)

	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodPost, "/api/plugins/rescan", nil)
	require.NoError(t, h.Rescan(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), `"id":"demo"`)
}

// contributionsPlugin test-only 假插件：只声明一条合法的右键菜单项。
type contributionsPlugin struct{}

func (contributionsPlugin) Meta() plugin.Meta {
	return plugin.Meta{ID: "contrib-demo", Name: "Contrib Demo", Builtin: true}
}
func (contributionsPlugin) Actions() []plugin.Action                   { return nil }
func (contributionsPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (contributionsPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (contributionsPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (contributionsPlugin) Contributions() []plugin.Contribution {
	return []plugin.Contribution{
		{ID: "demo-open", Surface: plugin.SurfaceEntryContextMenu, Action: "open", Label: "用 Demo 打开"},
	}
}

// newContributionsServer 真注册表 + 真 service 挂到 echo 上（本组用例要验「注册 → 启用 → 停用」整条链，
// 用 mock 只能验 handler 转手）。repos 传 nil —— Contributions 只读注册表，不碰库。
func newContributionsServer(t *testing.T) (*echo.Echo, *plugin.Registry) {
	t.Helper()
	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(contributionsPlugin{}))
	e := echo.New()
	handler.NewPluginHandler(service.NewPluginService(registry, nil, nil)).RegisterRoutes(e.Group("/api"))
	return e, registry
}

// TestPluginHandler_Contributions 启用的插件贡献 → 200 且按 surface 分组可见。
// 走真 HTTP 请求顺带证明 /plugins/contributions 没被 /plugins/:id 吃掉。
func TestPluginHandler_Contributions(t *testing.T) {
	e, _ := newContributionsServer(t)

	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/plugins/contributions", nil))
	require.Equal(t, http.StatusOK, rec.Code)

	var resp struct {
		Surfaces map[string][]plugin.Contribution `json:"surfaces"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	items := resp.Surfaces[string(plugin.SurfaceEntryContextMenu)]
	require.Len(t, items, 1)
	require.Equal(t, "demo-open", items[0].ID)
	require.Equal(t, "open", items[0].Action)
	require.Equal(t, plugin.SelectionNone, items[0].Selection, "宿主补的默认 selection 要出得去")
	// 归属插件由宿主注入：前端靠这个字段决定调哪个插件，插件自己不用填。
	require.Equal(t, "contrib-demo", items[0].Plugin)
	require.Contains(t, rec.Body.String(), `"plugin":"contrib-demo"`, "JSON 里必须带 plugin")
}

// TestPluginHandler_Invoke 界面直调：200 原样回插件结果；动作不存在 404；surface 未声明 400；插件执行失败 502 且带原因。
func TestPluginHandler_Invoke(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().Invoke(gomock.Any(), "demo", "open", gomock.Any()).
		DoAndReturn(func(_ context.Context, _, _ string, req plugin.InvokeRequest) (plugin.InvokeResult, error) {
			// body 里的 surface / selection / config 要原样递给 service
			require.Equal(t, plugin.SurfaceEntryContextMenu, req.Surface)
			require.Equal(t, []int64{10}, req.Selection.EntryIDs)
			require.Equal(t, "v", req.Config["k"])
			return plugin.InvokeResult{Message: "ok"}, nil
		})
	svc.EXPECT().Invoke(gomock.Any(), "demo", "ghost", gomock.Any()).
		Return(plugin.InvokeResult{}, service.ErrPluginActionNotFound)
	svc.EXPECT().Invoke(gomock.Any(), "demo", "open", gomock.Any()).
		Return(plugin.InvokeResult{}, service.ErrPluginSurfaceUndeclared)
	svc.EXPECT().Invoke(gomock.Any(), "demo", "open", gomock.Any()).
		Return(plugin.InvokeResult{}, service.PluginActionError{Reason: "推送失败：目标地址不可达（api.day.app）"})
	svc.EXPECT().Invoke(gomock.Any(), "demo", "open", gomock.Any()).
		Return(plugin.InvokeResult{}, fmt.Errorf("%w: 调用 /actions/open/invoke: dial unix: no such file", service.ErrPluginUnreachable))

	h := handler.NewPluginHandler(svc)
	body := map[string]any{
		"surface":   string(plugin.SurfaceEntryContextMenu),
		"selection": map[string]any{"entryIds": []int64{10}},
		"config":    map[string]string{"k": "v"},
	}

	call := func(actionID string) *httptest.ResponseRecorder {
		c, rec := newPluginTestContext(http.MethodPost, "/api/plugins/demo/actions/"+actionID+"/invoke", body, "id", "actionId")
		c.SetParamValues("demo", actionID)
		require.NoError(t, h.InvokePluginAction(c))
		return rec
	}

	// ① 正常：结果原样回给界面（插件自己给的文案）
	rec := call("open")
	require.Equal(t, http.StatusOK, rec.Code)
	require.JSONEq(t, `{"message":"ok"}`, rec.Body.String())

	// ② 动作不存在 → 404
	rec = call("ghost")
	require.Equal(t, http.StatusNotFound, rec.Code)

	// ③ 这个 surface 没声明 → 400
	rec = call("open")
	require.Equal(t, http.StatusBadRequest, rec.Code)

	// ④ 插件回话但报错 → 422 + 插件原话（不是网关故障：用户改一下就能过）
	rec = call("open")
	require.Equal(t, http.StatusUnprocessableEntity, rec.Code)
	var errBody struct {
		Error string `json:"error"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &errBody))
	require.Contains(t, errBody.Error, "api.day.app")

	// ⑤ 联系不上插件（进程没起 / 已退出）→ 502，且不把内部细节透给前端
	rec = call("open")
	require.Equal(t, http.StatusBadGateway, rec.Code)
	require.Contains(t, rec.Body.String(), "插件没有响应")
}

// TestPluginHandler_Invoke_CapabilityNotGranted 插件声明了能力但用户没授权 → 403（不是 502）。
// 前端 describeInvokeError 按状态码选标题：502 会显示「插件没有响应」，与「未获授权」自相矛盾。
func TestPluginHandler_Invoke_CapabilityNotGranted(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().Invoke(gomock.Any(), "demo", "search", gomock.Any()).
		Return(plugin.InvokeResult{}, fmt.Errorf("%w: network, theme.write", service.ErrPluginCapabilityNotGranted))

	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodPost, "/api/plugins/demo/actions/search/invoke",
		map[string]any{"surface": "app.command"}, "id", "actionId")
	c.SetParamValues("demo", "search")

	require.NoError(t, h.InvokePluginAction(c))
	require.Equal(t, http.StatusForbidden, rec.Code)
	require.JSONEq(t, `{"error":"插件未获授权该能力: network, theme.write"}`, rec.Body.String())
}

// TestPluginHandler_Invoke_BadBody 请求体不是 JSON → 400 统一错误（前端拿它当「参数坏了」）。
func TestPluginHandler_Invoke_BadBody(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	svc := mock.NewMockPluginService(ctrl)
	h := handler.NewPluginHandler(svc)

	req := httptest.NewRequest(http.MethodPost, "/api/plugins/demo/actions/open/invoke",
		strings.NewReader("{not json"))
	req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
	rec := httptest.NewRecorder()
	e := echo.New()
	c := e.NewContext(req, rec)
	c.SetParamNames("id", "actionId")
	c.SetParamValues("demo", "open")

	require.NoError(t, h.InvokePluginAction(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
	require.JSONEq(t, `{"error":"invalid request"}`, rec.Body.String())
}

// TestPluginHandler_InvokeRoute 路由在位：POST /api/plugins/:id/actions/:actionId/invoke 打到 InvokePluginAction。
func TestPluginHandler_InvokeRoute(t *testing.T) {
	e, _ := newContributionsServer(t)

	rec := httptest.NewRecorder()
	body := strings.NewReader(`{"surface":"app.command"}`)
	req := httptest.NewRequest(http.MethodPost, "/api/plugins/contrib-demo/actions/open/invoke", body)
	req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
	e.ServeHTTP(rec, req)

	// contrib-demo 没装这个动作 ⇒ 走真 service 回 404 且带我们的错误文案
	// （echo 自己的 404 是 {"message":"Not Found"} —— 有 "plugin action not found" 就证明路由打到了 handler）
	require.Equal(t, http.StatusNotFound, rec.Code)
	require.Contains(t, rec.Body.String(), "plugin action not found")
}

// TestPluginHandler_Contributions_Disabled 停用后 surfaces 必须是 {}（不是 null —— 前端要能直接遍历）。
func TestPluginHandler_Contributions_Disabled(t *testing.T) {
	e, registry := newContributionsServer(t)
	require.True(t, registry.SetEnabled("contrib-demo", false))

	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/plugins/contributions", nil))
	require.Equal(t, http.StatusOK, rec.Code)
	require.NotContains(t, rec.Body.String(), "null", "空结果不许序列化成 null")
	require.JSONEq(t, `{"surfaces":{}}`, rec.Body.String())
}

// TestPluginHandler_Uninstall 卸载外部插件 → 200，回包与 PATCH 同形（{plugins:[...]}）。
func TestPluginHandler_Uninstall(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().Uninstall(gomock.Any(), "ext1").Return(demoCatalog(), nil)

	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodDelete, "/api/plugins/ext1", nil, "id")
	c.SetParamValues("ext1")
	require.NoError(t, h.Uninstall(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), `"plugins"`)
}

// TestPluginHandler_Uninstall_Errors 内置插件不可卸载 → 409 + 中文口径；插件不存在 → 404。
func TestPluginHandler_Uninstall_Errors(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().Uninstall(gomock.Any(), "demo").Return(nil, service.ErrPluginBuiltinCannotUninstall)
	svc.EXPECT().Uninstall(gomock.Any(), "ghost").Return(nil, service.ErrPluginNotFound)

	h := handler.NewPluginHandler(svc)

	c, rec := newPluginTestContext(http.MethodDelete, "/api/plugins/demo", nil, "id")
	c.SetParamValues("demo")
	require.NoError(t, h.Uninstall(c))
	require.Equal(t, http.StatusConflict, rec.Code)
	require.Contains(t, rec.Body.String(), "内置插件不可卸载")

	c2, rec2 := newPluginTestContext(http.MethodDelete, "/api/plugins/ghost", nil, "id")
	c2.SetParamValues("ghost")
	require.NoError(t, h.Uninstall(c2))
	require.Equal(t, http.StatusNotFound, rec2.Code)
}

// credPluginService 在 mock 上补一个 PluginCredentials（只给 /plugins/:id/credentials 用）。
type credPluginService struct {
	*mock.MockPluginService
	sites     map[string]map[string]string
	err       error
	calledID  string
	putSite   string
	putValues map[string]string
}

func (c *credPluginService) PluginCredentials(_ context.Context, pluginID string) (map[string]map[string]string, error) {
	c.calledID = pluginID
	return c.sites, c.err
}

func (c *credPluginService) PutPluginCredentials(_ context.Context, pluginID, site string, values map[string]string) (map[string]map[string]string, error) {
	c.calledID = pluginID
	c.putSite = site
	c.putValues = values
	return c.sites, c.err
}

// TestPluginHandler_Credentials 站点凭证端点：只回声明过的站点、值掩码、未声明返回空。
func TestPluginHandler_Credentials(t *testing.T) {
	t.Run("声明了 bilibili：只回该站点且值掩码", func(t *testing.T) {
		ctrl := gomock.NewController(t)
		defer ctrl.Finish()
		svc := &credPluginService{
			MockPluginService: mock.NewMockPluginService(ctrl),
			sites:             map[string]map[string]string{"bilibili": {"cookie": "SESSDATA=real"}},
		}
		h := handler.NewPluginHandler(svc)
		c, rec := newPluginTestContext(http.MethodGet, "/api/plugins/comments/credentials", nil, "id")
		c.SetParamValues("comments")

		require.NoError(t, h.PluginCredentials(c))
		require.Equal(t, http.StatusOK, rec.Code)
		require.Equal(t, "comments", svc.calledID)

		var resp struct {
			Sites map[string]map[string]string `json:"sites"`
		}
		require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
		require.Equal(t, map[string]map[string]string{"bilibili": {"cookie": "SESSDATA=real"}}, resp.Sites)
	})

	t.Run("未声明：返回空 sites", func(t *testing.T) {
		ctrl := gomock.NewController(t)
		defer ctrl.Finish()
		svc := &credPluginService{
			MockPluginService: mock.NewMockPluginService(ctrl),
			sites:             map[string]map[string]string{},
		}
		h := handler.NewPluginHandler(svc)
		c, rec := newPluginTestContext(http.MethodGet, "/api/plugins/plain/credentials", nil, "id")
		c.SetParamValues("plain")

		require.NoError(t, h.PluginCredentials(c))
		require.Equal(t, http.StatusOK, rec.Code)
		require.JSONEq(t, `{"sites":{}}`, rec.Body.String())
	})

	t.Run("插件不存在：404", func(t *testing.T) {
		ctrl := gomock.NewController(t)
		defer ctrl.Finish()
		svc := &credPluginService{
			MockPluginService: mock.NewMockPluginService(ctrl),
			err:               service.ErrPluginNotFound,
		}
		h := handler.NewPluginHandler(svc)
		c, rec := newPluginTestContext(http.MethodGet, "/api/plugins/nope/credentials", nil, "id")
		c.SetParamValues("nope")

		require.NoError(t, h.PluginCredentials(c))
		require.Equal(t, http.StatusNotFound, rec.Code)
	})
}

// TestPluginHandler_PutCredentials 写站点凭证：转发 {site, values}，返回全部声明站点真值；
// 未声明站点 403。
func TestPluginHandler_PutCredentials(t *testing.T) {
	t.Run("声明站点：200 并转发参数", func(t *testing.T) {
		ctrl := gomock.NewController(t)
		defer ctrl.Finish()
		svc := &credPluginService{
			MockPluginService: mock.NewMockPluginService(ctrl),
			sites:             map[string]map[string]string{"bilibili": {"cookie": "NEW"}},
		}
		h := handler.NewPluginHandler(svc)
		c, rec := newPluginTestContext(http.MethodPut, "/api/plugins/comments/credentials",
			map[string]any{"site": "bilibili", "values": map[string]string{"cookie": "NEW"}}, "id")
		c.SetParamValues("comments")

		require.NoError(t, h.PutPluginCredentials(c))
		require.Equal(t, http.StatusOK, rec.Code)
		require.Equal(t, "comments", svc.calledID)
		require.Equal(t, "bilibili", svc.putSite)
		require.Equal(t, map[string]string{"cookie": "NEW"}, svc.putValues)
		require.JSONEq(t, `{"sites":{"bilibili":{"cookie":"NEW"}}}`, rec.Body.String())
	})

	t.Run("未声明站点：403", func(t *testing.T) {
		ctrl := gomock.NewController(t)
		defer ctrl.Finish()
		svc := &credPluginService{
			MockPluginService: mock.NewMockPluginService(ctrl),
			err:               service.ErrPluginCredentialSiteUndeclared,
		}
		h := handler.NewPluginHandler(svc)
		c, rec := newPluginTestContext(http.MethodPut, "/api/plugins/comments/credentials",
			map[string]any{"site": "zhihu", "values": map[string]string{"cookie": "x"}}, "id")
		c.SetParamValues("comments")

		require.NoError(t, h.PutPluginCredentials(c))
		require.Equal(t, http.StatusForbidden, rec.Code)
	})
}

// loginActionsPluginService 给 ListLoginActions 用的可选接口适配器（其余方法走 mock 基类）。
type loginActionsPluginService struct {
	*mock.MockPluginService
	actions []service.LoginAction
}

func (s *loginActionsPluginService) LoginActions(context.Context) []service.LoginAction {
	return s.actions
}

// TestPluginHandler_ListLoginActions 200：下发登录动作，字段形状对齐前端 PluginLoginAction。
func TestPluginHandler_ListLoginActions(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	svc := &loginActionsPluginService{
		MockPluginService: mock.NewMockPluginService(ctrl),
		actions: []service.LoginAction{
			{PluginID: "site-login", PluginName: "站点登录", Action: "start", Label: "扫码登录", Site: "bilibili", PollAction: "poll"},
		},
	}
	h := handler.NewPluginHandler(svc)

	c, rec := newPluginTestContext(http.MethodGet, "/api/plugins/login-actions", nil)
	require.NoError(t, h.ListLoginActions(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var resp struct {
		LoginActions []struct {
			PluginID   string `json:"pluginId"`
			PluginName string `json:"pluginName"`
			Action     string `json:"action"`
			Label      string `json:"label"`
			Site       string `json:"site"`
			PollAction string `json:"pollAction"`
		} `json:"loginActions"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	require.Len(t, resp.LoginActions, 1)
	require.Equal(t, "site-login", resp.LoginActions[0].PluginID)
	require.Equal(t, "站点登录", resp.LoginActions[0].PluginName)
	require.Equal(t, "start", resp.LoginActions[0].Action)
	require.Equal(t, "扫码登录", resp.LoginActions[0].Label)
	require.Equal(t, "bilibili", resp.LoginActions[0].Site)
	require.Equal(t, "poll", resp.LoginActions[0].PollAction)
}

// TestPluginHandler_ListLoginActions_Empty nil 动作列表下发为 []，不是 null。
func TestPluginHandler_ListLoginActions_Empty(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	svc := &loginActionsPluginService{MockPluginService: mock.NewMockPluginService(ctrl), actions: nil}
	h := handler.NewPluginHandler(svc)

	c, rec := newPluginTestContext(http.MethodGet, "/api/plugins/login-actions", nil)
	require.NoError(t, h.ListLoginActions(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), `"loginActions":[]`)
}

// TestPluginHandler_ListLoginActions_TwoSites 启用且已授权的两个站点动作都按形状下发。
func TestPluginHandler_ListLoginActions_TwoSites(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	svc := &loginActionsPluginService{
		MockPluginService: mock.NewMockPluginService(ctrl),
		actions: []service.LoginAction{
			{PluginID: "bilicomments", PluginName: "B站评论", Action: "login.start", Label: "扫码登录", Site: "bilibili", PollAction: "login.poll"},
			{PluginID: "zhihucomments", PluginName: "知乎评论", Action: "login.start", Label: "扫码登录", Site: "zhihu", PollAction: "login.poll"},
		},
	}
	h := handler.NewPluginHandler(svc)

	c, rec := newPluginTestContext(http.MethodGet, "/api/plugins/login-actions", nil)
	require.NoError(t, h.ListLoginActions(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var resp struct {
		LoginActions []struct {
			PluginID   string `json:"pluginId"`
			Action     string `json:"action"`
			Site       string `json:"site"`
			PollAction string `json:"pollAction"`
		} `json:"loginActions"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	require.Len(t, resp.LoginActions, 2)
	require.Equal(t, []string{"bilibili", "zhihu"}, []string{resp.LoginActions[0].Site, resp.LoginActions[1].Site})
}

// TestPluginHandler_ListLoginActions_Unavailable 服务不实现可选接口时 503。
func TestPluginHandler_ListLoginActions_Unavailable(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	svc := mock.NewMockPluginService(ctrl) // 未实现 LoginActions 可选接口
	h := handler.NewPluginHandler(svc)

	c, rec := newPluginTestContext(http.MethodGet, "/api/plugins/login-actions", nil)
	require.NoError(t, h.ListLoginActions(c))
	require.Equal(t, http.StatusServiceUnavailable, rec.Code)
}

// originalSiteMatchPluginService 给 ListOriginalSiteMatch 用的可选接口适配器（其余方法走 mock 基类）。
type originalSiteMatchPluginService struct {
	*mock.MockPluginService
	pluginID string
	matched  bool
}

func (s *originalSiteMatchPluginService) OriginalSiteMatch(context.Context, string) (string, bool) {
	return s.pluginID, s.matched
}

// TestPluginHandler_ListOriginalSiteMatch_Hit 200：命中插件，下发 matched=true 与 pluginId。
func TestPluginHandler_ListOriginalSiteMatch_Hit(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	svc := &originalSiteMatchPluginService{
		MockPluginService: mock.NewMockPluginService(ctrl),
		pluginID:          "wechatread",
		matched:           true,
	}
	h := handler.NewPluginHandler(svc)

	target := "/api/plugins/original-site?url=" + url.QueryEscape("https://mp.weixin.qq.com/s/abc?__biz=xyz")
	c, rec := newPluginTestContext(http.MethodGet, target, nil)
	require.NoError(t, h.ListOriginalSiteMatch(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var resp struct {
		Matched  bool   `json:"matched"`
		PluginID string `json:"pluginId"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	require.True(t, resp.Matched)
	require.Equal(t, "wechatread", resp.PluginID)
}

// TestPluginHandler_ListOriginalSiteMatch_Miss 200：未命中下发 matched=false，不带 pluginId。
func TestPluginHandler_ListOriginalSiteMatch_Miss(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	svc := &originalSiteMatchPluginService{
		MockPluginService: mock.NewMockPluginService(ctrl),
		matched:           false,
	}
	h := handler.NewPluginHandler(svc)

	target := "/api/plugins/original-site?url=" + url.QueryEscape("https://example.com/post/1")
	c, rec := newPluginTestContext(http.MethodGet, target, nil)
	require.NoError(t, h.ListOriginalSiteMatch(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), `"matched":false`)
	require.NotContains(t, rec.Body.String(), "pluginId")
}

// TestPluginHandler_ListOriginalSiteMatch_Unavailable 服务不实现可选接口时 503。
func TestPluginHandler_ListOriginalSiteMatch_Unavailable(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	svc := mock.NewMockPluginService(ctrl) // 未实现 OriginalSiteMatcher 可选接口
	h := handler.NewPluginHandler(svc)

	target := "/api/plugins/original-site?url=" + url.QueryEscape("https://example.com/post/1")
	c, rec := newPluginTestContext(http.MethodGet, target, nil)
	require.NoError(t, h.ListOriginalSiteMatch(c))
	require.Equal(t, http.StatusServiceUnavailable, rec.Code)
}

// ---- 宿主能力补齐：依赖状态投影 / 诊断端点 ----

func TestPluginHandler_ListIncludesResolvedDependencies(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	items := []plugin.CatalogItem{
		{
			Meta: plugin.Meta{
				ID: "app", Name: "App", Version: "1.0.0",
				Dependencies: []plugin.PluginDependency{{ID: "core", MinVersion: "1.2.0"}, {ID: "off"}, {ID: "ghost"}},
			},
		},
		{Meta: plugin.Meta{ID: "core", Name: "Core", Version: "1.2.0"}, Enabled: true},
		{Meta: plugin.Meta{ID: "off", Name: "Off", Version: "1.0.0"}, Enabled: false},
	}
	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().Catalog(gomock.Any()).Return(items, nil)

	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodGet, "/api/plugins", nil)
	require.NoError(t, h.List(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var resp struct {
		Plugins []struct {
			ID           string                           `json:"id"`
			Dependencies []service.PluginDependencyStatus `json:"dependencies"`
		} `json:"plugins"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	require.Len(t, resp.Plugins, 3)
	deps := resp.Plugins[0].Dependencies
	require.Len(t, deps, 3)
	require.Equal(t, service.PluginDependencyOK, deps[0].Code)
	require.True(t, deps[0].Satisfied)
	require.Equal(t, "Core", deps[0].Name)
	require.Equal(t, service.PluginDependencyDisabled, deps[1].Code)
	require.False(t, deps[1].Satisfied)
	require.Equal(t, service.PluginDependencyMissing, deps[2].Code)
	require.Empty(t, resp.Plugins[1].Dependencies)
}

type pluginDiagnosticsStubService struct {
	*mock.MockPluginService
	diag *service.PluginDiagnostics
	err  error
}

func (s pluginDiagnosticsStubService) PluginDiagnostics(context.Context, string) (*service.PluginDiagnostics, error) {
	return s.diag, s.err
}

func TestPluginHandler_Diagnostics(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	diag := &service.PluginDiagnostics{
		GeneratedAt: "2026-12-30T00:00:00Z",
		HostVersion: "1.5.0",
		SDKVersion:  plugin.SDKVersion,
		Plugin: service.PluginDiagnosticsPlugin{
			ID: "demo", Name: "Demo", Version: "1.0.0", Builtin: false, Enabled: true, Transport: "http",
		},
		Runtime:      service.PluginDiagnosticsRuntime{Running: true, PID: 1234},
		Dependencies: []service.PluginDependencyStatus{},
		Storage:      service.PluginDiagnosticsStorage{InstallSizeBytes: 2048, DataDirBytes: 512},
		LogTail:      "line\n",
	}
	svc := mock.NewMockPluginService(ctrl)
	h := handler.NewPluginHandler(pluginDiagnosticsStubService{MockPluginService: svc, diag: diag})
	c, rec := newPluginTestContext(http.MethodGet, "/api/plugins/demo/diagnostics", nil, "id")
	c.SetParamNames("id")
	c.SetParamValues("demo")
	require.NoError(t, h.Diagnostics(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var got service.PluginDiagnostics
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &got))
	require.Equal(t, "demo", got.Plugin.ID)
	require.Equal(t, "1.5.0", got.HostVersion)
	require.True(t, got.Runtime.Running)
	require.Equal(t, int64(512), got.Storage.DataDirBytes)
	require.Equal(t, "line\n", got.LogTail)
	require.NotContains(t, rec.Body.String(), "settings")
}

func TestPluginHandler_DiagnosticsErrors(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	// 不存在 → 404
	svc := mock.NewMockPluginService(ctrl)
	h := handler.NewPluginHandler(pluginDiagnosticsStubService{MockPluginService: svc, err: service.ErrPluginNotFound})
	c, rec := newPluginTestContext(http.MethodGet, "/api/plugins/missing/diagnostics", nil, "id")
	c.SetParamNames("id")
	c.SetParamValues("missing")
	require.NoError(t, h.Diagnostics(c))
	require.Equal(t, http.StatusNotFound, rec.Code)

	// 旧 service 未实现诊断能力 → 501
	plain := mock.NewMockPluginService(ctrl)
	h2 := handler.NewPluginHandler(plain)
	c2, rec2 := newPluginTestContext(http.MethodGet, "/api/plugins/demo/diagnostics", nil, "id")
	c2.SetParamNames("id")
	c2.SetParamValues("demo")
	require.NoError(t, h2.Diagnostics(c2))
	require.Equal(t, http.StatusNotImplemented, rec2.Code)
}
