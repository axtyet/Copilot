package handler_test

import (
	"errors"
	"net/http"
	"testing"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"krss/backend/internal/handler"
	"krss/backend/internal/service"
	"krss/backend/internal/service/mock"
)

// TestEntryHandler_OriginalSite_PluginHit 插件命中：200 回同源托管的 HTML。
func TestEntryHandler_OriginalSite_PluginHit(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockEntry := mock.NewMockEntryService(ctrl)
	mockReadability := mock.NewMockReadabilityService(ctrl)
	mockReadability.EXPECT().FetchOriginalSite(gomock.Any(), int64(42)).
		Return("<!DOCTYPE html><html><body><p>插件渲染正文</p></body></html>", nil)

	h := handler.NewEntryHandler(mockEntry, mockReadability)

	e := newTestEcho()
	c, rec := newTestContext(e, newJSONRequest(http.MethodGet, "/entries/42/original-site", nil))
	setPathParams(c, map[string]string{"id": "42"})

	require.NoError(t, h.OriginalSite(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), "插件渲染正文")
	// 安全审查 B P1-1：同源托管的原站 HTML 必须带 CSP sandbox / 禁脚本与 nosniff。
	csp := rec.Header().Get("Content-Security-Policy")
	require.Contains(t, csp, "script-src 'none'")
	require.Contains(t, csp, "sandbox")
	require.Equal(t, "nosniff", rec.Header().Get("X-Content-Type-Options"))
	require.Equal(t, "no-referrer", rec.Header().Get("Referrer-Policy"))
	require.Equal(t, "no-store", rec.Header().Get("Cache-Control"))
}

// TestEntryHandler_OriginalSite_NotSupported 无插件接管（ErrInvalid）：400，前端退回直接嵌原 URL。
func TestEntryHandler_OriginalSite_NotSupported(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockEntry := mock.NewMockEntryService(ctrl)
	mockReadability := mock.NewMockReadabilityService(ctrl)
	mockReadability.EXPECT().FetchOriginalSite(gomock.Any(), int64(43)).
		Return("", service.ErrInvalid)

	h := handler.NewEntryHandler(mockEntry, mockReadability)

	e := newTestEcho()
	c, rec := newTestContext(e, newJSONRequest(http.MethodGet, "/entries/43/original-site", nil))
	setPathParams(c, map[string]string{"id": "43"})

	require.NoError(t, h.OriginalSite(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
	require.Contains(t, rec.Body.String(), "original site not supported")
}

// TestEntryHandler_OriginalSite_NotFound 条目不存在：404。
func TestEntryHandler_OriginalSite_NotFound(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockEntry := mock.NewMockEntryService(ctrl)
	mockReadability := mock.NewMockReadabilityService(ctrl)
	mockReadability.EXPECT().FetchOriginalSite(gomock.Any(), int64(44)).
		Return("", service.ErrNotFound)

	h := handler.NewEntryHandler(mockEntry, mockReadability)

	e := newTestEcho()
	c, rec := newTestContext(e, newJSONRequest(http.MethodGet, "/entries/44/original-site", nil))
	setPathParams(c, map[string]string{"id": "44"})

	require.NoError(t, h.OriginalSite(c))
	require.Equal(t, http.StatusNotFound, rec.Code)
}

// TestEntryHandler_OriginalSite_RenderFailed 插件/抓取报错：502，不吞成 200 空页。
func TestEntryHandler_OriginalSite_RenderFailed(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockEntry := mock.NewMockEntryService(ctrl)
	mockReadability := mock.NewMockReadabilityService(ctrl)
	mockReadability.EXPECT().FetchOriginalSite(gomock.Any(), int64(45)).
		Return("", errors.New("render boom"))

	h := handler.NewEntryHandler(mockEntry, mockReadability)

	e := newTestEcho()
	c, rec := newTestContext(e, newJSONRequest(http.MethodGet, "/entries/45/original-site", nil))
	setPathParams(c, map[string]string{"id": "45"})

	require.NoError(t, h.OriginalSite(c))
	require.Equal(t, http.StatusBadGateway, rec.Code)
	require.NotContains(t, rec.Body.String(), "render boom", "502 不回显内部错误细节")
}

// TestEntryHandler_OriginalSite_InvalidID 路径 id 非法：400，不进服务层。
func TestEntryHandler_OriginalSite_InvalidID(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockEntry := mock.NewMockEntryService(ctrl)
	mockReadability := mock.NewMockReadabilityService(ctrl)

	h := handler.NewEntryHandler(mockEntry, mockReadability)

	e := newTestEcho()
	c, rec := newTestContext(e, newJSONRequest(http.MethodGet, "/entries/abc/original-site", nil))
	setPathParams(c, map[string]string{"id": "abc"})

	require.NoError(t, h.OriginalSite(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
}
