package handler_test

import (
	"context"
	"net/http"
	"net/url"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/handler"
	"krss/backend/internal/service"
)

type fakeNetHostsPluginService struct {
	service.PluginService
	result  service.PluginNetHostsResult
	err     error
	gotID   string
	gotOrig string
}

func (f *fakeNetHostsPluginService) NetHosts(_ context.Context, pluginID string) (service.PluginNetHostsResult, error) {
	f.gotID = pluginID
	return f.result, f.err
}

func (f *fakeNetHostsPluginService) AddNetHost(_ context.Context, pluginID, origin string) (service.PluginNetHostsResult, error) {
	f.gotID = pluginID
	f.gotOrig = origin
	return f.result, f.err
}

func (f *fakeNetHostsPluginService) RemoveNetHost(_ context.Context, pluginID, origin string) (service.PluginNetHostsResult, error) {
	f.gotID = pluginID
	f.gotOrig = origin
	return f.result, f.err
}

func TestPluginHandler_NetHostsGet(t *testing.T) {
	svc := &fakeNetHostsPluginService{result: service.PluginNetHostsResult{
		DeclaredHosts: []string{"*"},
		UserHosts:     []string{"http://192.168.1.9:8080"},
	}}
	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodGet, "/api/plugins/probe/net/hosts", nil, "id")
	c.SetParamValues("probe")
	require.NoError(t, h.NetHosts(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, "probe", svc.gotID)
	require.Contains(t, rec.Body.String(), `"declaredHosts":["*"]`)
	require.Contains(t, rec.Body.String(), `"userHosts":["http://192.168.1.9:8080"]`)
}

func TestPluginHandler_NetHostsGet_NormalizesNilSlices(t *testing.T) {
	svc := &fakeNetHostsPluginService{}
	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodGet, "/api/plugins/probe/net/hosts", nil, "id")
	c.SetParamValues("probe")
	require.NoError(t, h.NetHosts(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), `"declaredHosts":[]`)
	require.Contains(t, rec.Body.String(), `"userHosts":[]`)
}

func TestPluginHandler_NetHostsPost(t *testing.T) {
	svc := &fakeNetHostsPluginService{result: service.PluginNetHostsResult{
		DeclaredHosts: []string{"*"},
		UserHosts:     []string{"http://192.168.1.9:8080"},
	}}
	h := handler.NewPluginHandler(svc)
	c, rec := newPluginTestContext(http.MethodPost, "/api/plugins/probe/net/hosts", map[string]string{"origin": " http://192.168.1.9:8080 "}, "id")
	c.SetParamValues("probe")
	require.NoError(t, h.AddNetHost(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, "probe", svc.gotID)
	require.Equal(t, "http://192.168.1.9:8080", svc.gotOrig, "origin 去首尾空白后传给服务")
	require.Contains(t, rec.Body.String(), `"userHosts":["http://192.168.1.9:8080"]`)
}

func TestPluginHandler_NetHostsPost_BadJSON(t *testing.T) {
	h := handler.NewPluginHandler(&fakeNetHostsPluginService{})
	c, rec := newPluginTestContext(http.MethodPost, "/api/plugins/probe/net/hosts", "not-an-object", "id")
	c.SetParamValues("probe")
	require.NoError(t, h.AddNetHost(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestPluginHandler_NetHostsPost_Errors(t *testing.T) {
	cases := []struct {
		name string
		err  error
		want int
	}{
		{"invalid origin", service.ErrInvalid, http.StatusBadRequest},
		{"plugin not found mapped as invalid", service.ErrInvalid, http.StatusBadRequest},
		{"quota", service.ErrPluginNetHostQuota, http.StatusConflict},
		{"store unavailable", service.ErrPluginNetHostStoreUnavailable, http.StatusInternalServerError},
		{"unknown plugin GET style", service.ErrPluginNotFound, http.StatusNotFound},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			svc := &fakeNetHostsPluginService{err: tc.err}
			h := handler.NewPluginHandler(svc)
			c, rec := newPluginTestContext(http.MethodPost, "/api/plugins/probe/net/hosts", map[string]string{"origin": "http://x"}, "id")
			c.SetParamValues("probe")
			require.NoError(t, h.AddNetHost(c))
			require.Equal(t, tc.want, rec.Code)
			require.Contains(t, rec.Body.String(), `"error"`)
		})
	}
}

func TestPluginHandler_NetHostsDelete(t *testing.T) {
	svc := &fakeNetHostsPluginService{result: service.PluginNetHostsResult{
		DeclaredHosts: []string{"*"},
		UserHosts:     []string{},
	}}
	h := handler.NewPluginHandler(svc)
	target := "/api/plugins/probe/net/hosts?origin=" + url.QueryEscape("http://192.168.1.9:8080")
	c, rec := newPluginTestContext(http.MethodDelete, target, nil, "id")
	c.SetParamValues("probe")
	require.NoError(t, h.RemoveNetHost(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, "probe", svc.gotID)
	require.Equal(t, "http://192.168.1.9:8080", svc.gotOrig, "查询串里的 origin 应解码后传给服务")
}

func TestPluginHandler_NetHosts_ServiceUnavailable(t *testing.T) {
	// 只实现基础 PluginService、不提供 hosts 能力时三个入口都回 503。
	var base service.PluginService
	h := handler.NewPluginHandler(base)
	c, rec := newPluginTestContext(http.MethodGet, "/api/plugins/probe/net/hosts", nil, "id")
	require.NoError(t, h.NetHosts(c))
	require.Equal(t, http.StatusServiceUnavailable, rec.Code)

	c, rec = newPluginTestContext(http.MethodPost, "/api/plugins/probe/net/hosts", map[string]string{"origin": "http://x"}, "id")
	require.NoError(t, h.AddNetHost(c))
	require.Equal(t, http.StatusServiceUnavailable, rec.Code)

	c, rec = newPluginTestContext(http.MethodDelete, "/api/plugins/probe/net/hosts?origin=http%3A%2F%2Fx", nil, "id")
	require.NoError(t, h.RemoveNetHost(c))
	require.Equal(t, http.StatusServiceUnavailable, rec.Code)
}
