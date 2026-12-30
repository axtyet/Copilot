package handler_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"github.com/labstack/echo/v4"
	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/handler"
	"krss/backend/internal/service"
)

// bundleSettingsStub 最小内存设置仓储：插件包导入列表存在 settings 里，handler 测试不接真库。
type bundleSettingsStub struct{ values map[string]string }

func (s *bundleSettingsStub) Get(_ context.Context, key string) (*model.Setting, error) {
	v, ok := s.values[key]
	if !ok {
		return nil, nil
	}
	return &model.Setting{Key: key, Value: v}, nil
}
func (s *bundleSettingsStub) Set(_ context.Context, key, value string) error {
	s.values[key] = value
	return nil
}
func (s *bundleSettingsStub) SetMany(_ context.Context, values map[string]string) error {
	for k, v := range values {
		s.values[k] = v
	}
	return nil
}
func (s *bundleSettingsStub) GetByPrefix(_ context.Context, prefix string) ([]model.Setting, error) {
	var out []model.Setting
	for k, v := range s.values {
		if strings.HasPrefix(k, prefix) {
			out = append(out, model.Setting{Key: k, Value: v})
		}
	}
	return out, nil
}
func (s *bundleSettingsStub) Delete(_ context.Context, key string) error {
	delete(s.values, key)
	return nil
}
func (s *bundleSettingsStub) DeleteByPrefix(_ context.Context, prefix string) (int64, error) {
	var n int64
	for k := range s.values {
		if strings.HasPrefix(k, prefix) {
			delete(s.values, k)
			n++
		}
	}
	return n, nil
}

func newBundleHandlerServer(t *testing.T) *echo.Echo {
	t.Helper()
	registry := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"version":1,"plugins":[
			{"id":"bark","name":"Bark 推送","description":"推送到手机","version":"1.1.0","platforms":{}}
		]}`))
	}))
	t.Cleanup(registry.Close)
	svc := service.NewPluginService(
		plugin.NewRegistry(),
		&fakePluginRepo{},
		&bundleSettingsStub{values: map[string]string{}},
		service.WithPluginMarket(registry.URL, registry.Client()),
		service.WithPluginTopic("off"),
	)
	e := echo.New()
	handler.NewPluginHandler(svc).RegisterRoutes(e.Group("/api"))
	return e
}

func TestPluginBundleHandler_ImportAndRemove(t *testing.T) {
	registry := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"version":1,"plugins":[
			{"id":"bark","name":"Bark 推送","description":"推送到手机","version":"1.1.0","platforms":{}}
		]}`))
	}))
	defer registry.Close()
	bundle := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"id":"starter","name":"开箱即用","description":"常用组合","plugins":[{"url":"`+registry.URL+`#bark"}]}`))
	}))
	defer bundle.Close()
	e := newBundleHandlerServer(t)

	rec := doPOSTJSON(t, e, "/api/plugins/market/bundles/import", `{"url":"`+bundle.URL+`"}`)
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	var resp struct {
		Bundle service.MarketItem `json:"bundle"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
	bundleID := resp.Bundle.ID
	require.True(t, strings.HasPrefix(bundleID, "imported:"), bundleID)
	require.True(t, strings.HasSuffix(bundleID, ":starter"), bundleID)
	require.Equal(t, "bundle", resp.Bundle.Kind)
	require.True(t, resp.Bundle.Imported)

	// 导入后进入市场清单。
	rec = doGET(t, e, "/api/plugins/market")
	require.Equal(t, http.StatusOK, rec.Code)
	var market struct {
		Plugins []service.MarketItem `json:"plugins"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &market))
	require.NotEmpty(t, market.Plugins)
	foundImported := false
	for _, it := range market.Plugins {
		if it.ID == bundleID {
			foundImported = true
		}
	}
	require.True(t, foundImported, "导入包应进入市场清单")

	// 移除导入：204，清单里不再有它。
	req := httptest.NewRequest(http.MethodDelete, "/api/plugins/market/bundles/imported?url="+url.QueryEscape(bundle.URL), nil)
	delRec := httptest.NewRecorder()
	e.ServeHTTP(delRec, req)
	require.Equal(t, http.StatusNoContent, delRec.Code)
	rec = doGET(t, e, "/api/plugins/market")
	require.Equal(t, http.StatusOK, rec.Code)
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &market))
	for _, it := range market.Plugins {
		require.NotEqual(t, bundleID, it.ID)
	}
}

func TestPluginBundleHandler_ImportBadRequest(t *testing.T) {
	e := newBundleHandlerServer(t)
	rec := doPOSTJSON(t, e, "/api/plugins/market/bundles/import", `{"url":"ftp://example.com/a.json"}`)
	require.Equal(t, http.StatusBadRequest, rec.Code, rec.Body.String())
	rec = doPOSTJSON(t, e, "/api/plugins/market/bundles/import", `{}`)
	require.Equal(t, http.StatusBadRequest, rec.Code, rec.Body.String())
	require.Contains(t, rec.Body.String(), "缺少插件包链接")
	rec = doPOSTJSON(t, e, "/api/plugins/market/bundles/import", `{not json`)
	require.Equal(t, http.StatusBadRequest, rec.Code, rec.Body.String())
	require.Contains(t, rec.Body.String(), "请求格式不正确")
}

func TestPluginBundleHandler_InstalledRecordAndRemove(t *testing.T) {
	registry := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"version":1,"plugins":[
			{"id":"bark","name":"Bark 推送","description":"推送到手机","version":"1.1.0","platforms":{}}
		]}`))
	}))
	defer registry.Close()
	bundle := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"schemaVersion":1,"id":"combo","name":"测试组合","description":"组合包","plugins":[{"url":"`+registry.URL+`#bark"}]}`))
	}))
	defer bundle.Close()
	e := newBundleHandlerServer(t)

	rec := doPOSTJSON(t, e, "/api/plugins/market/bundles/import", `{"url":"`+bundle.URL+`"}`)
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	var imported struct {
		Bundle service.MarketItem `json:"bundle"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &imported))
	bundleID := imported.Bundle.ID
	require.True(t, strings.HasPrefix(bundleID, "imported:"), bundleID)
	require.True(t, strings.HasSuffix(bundleID, ":combo"), bundleID)

	// 加入已安装：返回带 bundleInstalled 的条目。
	rec = doPOSTJSON(t, e, "/api/plugins/market/bundles/installed", `{"id":"`+bundleID+`"}`)
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	var added struct {
		Bundle service.MarketItem `json:"bundle"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &added))
	require.True(t, added.Bundle.BundleInstalled)
	require.Equal(t, bundleID, added.Bundle.ID)

	// 移除已安装记录（仅移除包）：200，返回 plugins 数组（该环境没有已装插件）。
	req := httptest.NewRequest(http.MethodDelete, "/api/plugins/market/bundles/installed?id="+url.QueryEscape(bundleID), nil)
	delRec := httptest.NewRecorder()
	e.ServeHTTP(delRec, req)
	require.Equal(t, http.StatusOK, delRec.Code, delRec.Body.String())
	var removed struct {
		Plugins []json.RawMessage             `json:"plugins"`
		Failed  []service.BundleMemberFailure `json:"failed"`
	}
	require.NoError(t, json.Unmarshal(delRec.Body.Bytes(), &removed))
	require.NotNil(t, removed.Plugins)
	require.Empty(t, removed.Failed)

	// 再移除同一条记录：404。
	req = httptest.NewRequest(http.MethodDelete, "/api/plugins/market/bundles/installed?id="+url.QueryEscape(bundleID), nil)
	delRec = httptest.NewRecorder()
	e.ServeHTTP(delRec, req)
	require.Equal(t, http.StatusNotFound, delRec.Code, delRec.Body.String())

	// 未知插件包：404；缺 id / 非法 JSON：400。
	rec = doPOSTJSON(t, e, "/api/plugins/market/bundles/installed", `{"id":"nope"}`)
	require.Equal(t, http.StatusNotFound, rec.Code, rec.Body.String())
	rec = doPOSTJSON(t, e, "/api/plugins/market/bundles/installed", `{}`)
	require.Equal(t, http.StatusBadRequest, rec.Code, rec.Body.String())
	require.Contains(t, rec.Body.String(), "缺少插件包 id")
	rec = doPOSTJSON(t, e, "/api/plugins/market/bundles/installed", `{bad`)
	require.Equal(t, http.StatusBadRequest, rec.Code, rec.Body.String())
	require.Contains(t, rec.Body.String(), "请求格式不正确")

	req = httptest.NewRequest(http.MethodDelete, "/api/plugins/market/bundles/installed", nil)
	delRec = httptest.NewRecorder()
	e.ServeHTTP(delRec, req)
	require.Equal(t, http.StatusBadRequest, delRec.Code, delRec.Body.String())
}
