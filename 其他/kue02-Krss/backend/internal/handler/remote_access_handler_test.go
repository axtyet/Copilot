package handler_test

import (
	"encoding/json"
	"errors"
	"net/http"
	"testing"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/handler"
	"krss/backend/internal/service"
	"krss/backend/internal/service/mock"
)

// TestPluginHandler_RemoteAccess 返回冻结契约形状：items 数组，每条带 pluginId/state/
// enabled/granted/endpoints；插件侧状态原样透传。
func TestPluginHandler_RemoteAccess(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	svcResult := service.RemoteAccessListResult{Items: []service.RemoteAccessItem{
		{
			PluginID: "demo-tunnel", Name: "临时隧道", State: plugin.RemoteAccessStateRunning,
			Enabled: true, Granted: true,
			Endpoints: []plugin.RemoteAccessEndpoint{{
				Label: "临时隧道", URL: "https://example.trycloudflare.com", Kind: plugin.RemoteAccessKindPublic,
			}},
		},
		{
			PluginID: "off-tunnel", Name: "停用隧道", State: "disabled", Enabled: false,
			Endpoints: []plugin.RemoteAccessEndpoint{},
		},
	}}

	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().RemoteAccessList(gomock.Any()).Return(svcResult, nil)

	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodGet, "/api/remote-access", nil)
	require.NoError(t, h.RemoteAccess(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var resp struct {
		Items []struct {
			PluginID  string `json:"pluginId"`
			Name      string `json:"name"`
			State     string `json:"state"`
			Enabled   bool   `json:"enabled"`
			Granted   bool   `json:"granted"`
			Endpoints []struct {
				Label string `json:"label"`
				URL   string `json:"url"`
				Kind  string `json:"kind"`
			} `json:"endpoints"`
		} `json:"items"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	require.Len(t, resp.Items, 2)

	running := resp.Items[0]
	require.Equal(t, "demo-tunnel", running.PluginID)
	require.Equal(t, plugin.RemoteAccessStateRunning, running.State)
	require.True(t, running.Enabled)
	require.True(t, running.Granted)
	require.Len(t, running.Endpoints, 1)
	require.Equal(t, "https://example.trycloudflare.com", running.Endpoints[0].URL)

	disabled := resp.Items[1]
	require.Equal(t, "off-tunnel", disabled.PluginID)
	require.Equal(t, "disabled", disabled.State)
	require.False(t, disabled.Enabled)
	require.Empty(t, disabled.Endpoints)
}

// TestPluginHandler_RemoteAccess_EmptyList 空清单返回 {"items":[]}，不是 null。
func TestPluginHandler_RemoteAccess_EmptyList(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().RemoteAccessList(gomock.Any()).Return(service.RemoteAccessListResult{Items: []service.RemoteAccessItem{}}, nil)

	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodGet, "/api/remote-access", nil)
	require.NoError(t, h.RemoteAccess(c))
	require.Equal(t, http.StatusOK, rec.Code)

	var raw map[string]json.RawMessage
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &raw))
	require.Equal(t, "[]", string(raw["items"]), "空清单必须是空数组，前端依赖它做空态判断")
}

// TestPluginHandler_RemoteAccess_ServiceError 服务层出错走统一错误响应（500），不返回半截清单。
func TestPluginHandler_RemoteAccess_ServiceError(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	svc := mock.NewMockPluginService(ctrl)
	svc.EXPECT().RemoteAccessList(gomock.Any()).Return(service.RemoteAccessListResult{}, errors.New("授权仓储不可用"))

	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodGet, "/api/remote-access", nil)
	require.NoError(t, h.RemoteAccess(c))
	require.Equal(t, http.StatusInternalServerError, rec.Code, "服务层出错必须回统一 500，而不是 200 或半截清单")
	var body map[string]any
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &body))
	require.NotContains(t, body, "items", "出错时不应返回清单字段")
}
