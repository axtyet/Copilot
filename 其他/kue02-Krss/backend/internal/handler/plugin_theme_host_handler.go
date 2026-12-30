package handler

import (
	"context"
	"errors"
	"net/http"
	"strings"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"

	"github.com/labstack/echo/v4"
)

// 主题库 token 域 API（插件凭自身 token 访问）：
//
//	GET    /api/plugins/:id/host/themes         列出条目（theme:read）
//	GET    /api/plugins/:id/host/themes/:tid    读取详情（theme:read）
//	DELETE /api/plugins/:id/host/themes/:tid    删除导入主题（theme.write；内置主题不可删）
//
// 权限门禁在 service 层；这里只解析路径与映射错误状态。

type pluginThemeHostService interface {
	PluginHostThemes(ctx context.Context, pluginID string) ([]plugin.HostTheme, error)
	PluginHostTheme(ctx context.Context, pluginID, themeID string) (plugin.HostThemeDetail, error)
	PluginHostDeleteTheme(ctx context.Context, pluginID, themeID string) error
}

func (h *PluginHandler) themeHostService(c echo.Context) (pluginThemeHostService, bool) {
	svc, ok := h.service.(pluginThemeHostService)
	if !ok {
		_ = c.JSON(http.StatusNotImplemented, errorResponse{Error: "当前部署未接主题库 API"})
	}
	return svc, ok
}

// PluginHostThemes godoc
// @Summary 列出主题库导入主题（插件 token 域，theme:read）
// @Tags plugins
// @Produce json
// @Param id path string true "插件 id"
// @Success 200 {object} plugin.HostThemesResponse
// @Router /api/plugins/{id}/host/themes [get]
func (h *PluginHandler) PluginHostThemes(c echo.Context) error {
	svc, ok := h.themeHostService(c)
	if !ok {
		return nil
	}
	themes, err := svc.PluginHostThemes(c.Request().Context(), strings.TrimSpace(c.Param("id")))
	if err != nil {
		return h.writeHostDataError(c, err)
	}
	if themes == nil {
		themes = []plugin.HostTheme{}
	}
	return c.JSON(http.StatusOK, plugin.HostThemesResponse{Themes: themes})
}

// PluginHostTheme godoc
// @Summary 读取单条主题详情（插件 token 域，theme:read）
// @Tags plugins
// @Produce json
// @Param id path string true "插件 id"
// @Param themeId path string true "主题 id"
// @Success 200 {object} plugin.HostThemeDetail
// @Failure 404 {object} errorResponse
// @Router /api/plugins/{id}/host/themes/{themeId} [get]
func (h *PluginHandler) PluginHostTheme(c echo.Context) error {
	svc, ok := h.themeHostService(c)
	if !ok {
		return nil
	}
	detail, err := svc.PluginHostTheme(c.Request().Context(), strings.TrimSpace(c.Param("id")), strings.TrimSpace(c.Param("themeId")))
	if err != nil {
		return h.writeHostDataError(c, err)
	}
	return c.JSON(http.StatusOK, detail)
}

// PluginHostDeleteTheme godoc
// @Summary 删除一条导入主题（插件 token 域，theme.write；内置主题不可删）
// @Tags plugins
// @Produce json
// @Param id path string true "插件 id"
// @Param themeId path string true "主题 id"
// @Success 204
// @Failure 400 {object} errorResponse
// @Failure 403 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /api/plugins/{id}/host/themes/{themeId} [delete]
func (h *PluginHandler) PluginHostDeleteTheme(c echo.Context) error {
	svc, ok := h.themeHostService(c)
	if !ok {
		return nil
	}
	err := svc.PluginHostDeleteTheme(c.Request().Context(), strings.TrimSpace(c.Param("id")), strings.TrimSpace(c.Param("themeId")))
	if err != nil {
		if errors.Is(err, service.ErrPluginThemeBuiltinProtected) {
			return c.JSON(http.StatusForbidden, errorResponse{Error: err.Error()})
		}
		return h.writeHostDataError(c, err)
	}
	return c.NoContent(http.StatusNoContent)
}
