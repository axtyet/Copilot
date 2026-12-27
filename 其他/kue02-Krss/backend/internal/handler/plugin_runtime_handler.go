package handler

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"

	"github.com/labstack/echo/v4"

	"krss/backend/internal/service"
)

// 运行时扩展 HTTP 层（P4-3 异步任务 / P4-4 Provider）。
// 与既有 PluginNet / DataTokenResolver 同一取舍：能力走类型断言取，不往 PluginService 大接口加方法。

type pluginTaskController interface {
	SubmitTask(ctx context.Context, pluginID, handler string, input json.RawMessage) (*service.PluginTaskState, error)
	GetTask(ctx context.Context, pluginID, taskID string) (*service.PluginTaskState, error)
	ListTasks(ctx context.Context, pluginID string) ([]service.PluginTaskState, error)
	CancelTask(ctx context.Context, pluginID, taskID string) error
}

type pluginProviderController interface {
	Providers(ctx context.Context, kind string) ([]service.ProviderInfo, error)
	SelectProvider(ctx context.Context, kind, pluginID, id string) error
}

// ---- 异步任务（P4-3）----

type submitTaskRequest struct {
	Handler string          `json:"handler"`
	Input   json.RawMessage `json:"input,omitempty"`
}

// SubmitPluginTask godoc
// @Summary 提交一个插件后台任务
// @Tags plugins
// @Accept json
// @Produce json
// @Router /api/plugins/{id}/tasks [post]
// @Param id path string true "插件 id"
// @Param body body submitTaskRequest true "任务处理器 + 输入"
// @Success 200 {object} service.PluginTaskState
// @Failure 404 {object} errorResponse
// @Failure 500 {object} errorResponse
func (h *PluginHandler) SubmitPluginTask(c echo.Context) error {
	ctl, ok := h.service.(pluginTaskController)
	if !ok {
		return writeServiceError(c, service.ErrTaskStorageUnavailable)
	}
	var req submitTaskRequest
	if err := c.Bind(&req); err != nil {
		return writeServiceError(c, service.ErrInvalid)
	}
	state, err := ctl.SubmitTask(c.Request().Context(), strings.TrimSpace(c.Param("id")), strings.TrimSpace(req.Handler), req.Input)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, state)
}

// ListPluginTasks godoc
// @Summary 列一个插件的后台任务
// @Tags plugins
// @Produce json
// @Router /api/plugins/{id}/tasks [get]
// @Param id path string true "插件 id"
// @Success 200 {object} object
func (h *PluginHandler) ListPluginTasks(c echo.Context) error {
	ctl, ok := h.service.(pluginTaskController)
	if !ok {
		return c.JSON(http.StatusOK, map[string]any{"tasks": []any{}})
	}
	tasks, err := ctl.ListTasks(c.Request().Context(), strings.TrimSpace(c.Param("id")))
	if err != nil {
		return writeServiceError(c, err)
	}
	if tasks == nil {
		tasks = []service.PluginTaskState{}
	}
	return c.JSON(http.StatusOK, map[string]any{"tasks": tasks})
}

// GetPluginTask godoc
// @Summary 查一个后台任务状态
// @Tags plugins
// @Produce json
// @Router /api/plugins/{id}/tasks/{taskId} [get]
// @Param id path string true "插件 id"
// @Param taskId path string true "任务 id"
// @Success 200 {object} service.PluginTaskState
// @Failure 404 {object} errorResponse
func (h *PluginHandler) GetPluginTask(c echo.Context) error {
	ctl, ok := h.service.(pluginTaskController)
	if !ok {
		return writeServiceError(c, service.ErrTaskStorageUnavailable)
	}
	state, err := ctl.GetTask(c.Request().Context(), strings.TrimSpace(c.Param("id")), strings.TrimSpace(c.Param("taskId")))
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, state)
}

// CancelPluginTask godoc
// @Summary 取消一个后台任务
// @Tags plugins
// @Router /api/plugins/{id}/tasks/{taskId}/cancel [post]
// @Param id path string true "插件 id"
// @Param taskId path string true "任务 id"
// @Success 200 {object} map[string]bool
// @Failure 404 {object} errorResponse
// @Failure 409 {object} errorResponse
func (h *PluginHandler) CancelPluginTask(c echo.Context) error {
	ctl, ok := h.service.(pluginTaskController)
	if !ok {
		return writeServiceError(c, service.ErrTaskStorageUnavailable)
	}
	if err := ctl.CancelTask(c.Request().Context(), strings.TrimSpace(c.Param("id")), strings.TrimSpace(c.Param("taskId"))); err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]bool{"cancelled": true})
}

// ---- Provider 注册表（P4-4）----

// ListProviders godoc
// @Summary 列出当前可用 Provider（可按 kind 过滤）
// @Tags plugins
// @Produce json
// @Router /api/plugins/providers [get]
// @Param kind query string false "设施类别"
// @Success 200 {object} object
func (h *PluginHandler) ListProviders(c echo.Context) error {
	ctl, ok := h.service.(pluginProviderController)
	if !ok {
		return c.JSON(http.StatusOK, map[string]any{"providers": []any{}})
	}
	providers, err := ctl.Providers(c.Request().Context(), strings.TrimSpace(c.QueryParam("kind")))
	if err != nil {
		return writeServiceError(c, err)
	}
	if providers == nil {
		providers = []service.ProviderInfo{}
	}
	return c.JSON(http.StatusOK, map[string]any{"providers": providers})
}

type selectProviderRequest struct {
	PluginID string `json:"pluginId"`
	ID       string `json:"id"`
}

// SelectProvider godoc
// @Summary 选择某类生效的 Provider
// @Tags plugins
// @Accept json
// @Router /api/plugins/providers/{kind} [put]
// @Param kind path string true "设施类别"
// @Param body body selectProviderRequest true "选中的插件与 Provider"
// @Success 200 {object} map[string]bool
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
func (h *PluginHandler) SelectProvider(c echo.Context) error {
	ctl, ok := h.service.(pluginProviderController)
	if !ok {
		return writeServiceError(c, service.ErrInvalid)
	}
	var req selectProviderRequest
	if err := c.Bind(&req); err != nil {
		return writeServiceError(c, service.ErrInvalid)
	}
	if err := ctl.SelectProvider(c.Request().Context(), strings.TrimSpace(c.Param("kind")), strings.TrimSpace(req.PluginID), strings.TrimSpace(req.ID)); err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]bool{"selected": true})
}
