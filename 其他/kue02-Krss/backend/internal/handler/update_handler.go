package handler

import (
	"net/http"

	"github.com/labstack/echo/v4"

	"krss/backend/internal/service"
)

// UpdateHandler 检查 Krss 自身是否有新版本，并处理更新通道与容器内自更新。
type UpdateHandler struct {
	service service.UpdateService
}

func NewUpdateHandler(svc service.UpdateService) *UpdateHandler {
	return &UpdateHandler{service: svc}
}

// UpdateChannelRequest PUT /api/update/channel 请求体。
type UpdateChannelRequest struct {
	Channel string `json:"channel" example:"dev"`
}

// UpdateApplyRequest POST /api/update/apply 请求体（可省略，默认不使用代理）。
type UpdateApplyRequest struct {
	UseProxy bool `json:"useProxy" example:"true"`
}

func (h *UpdateHandler) RegisterRoutes(g *echo.Group) {
	g.GET("/update/check", h.Check)
	g.PUT("/update/channel", h.SetChannel)
	g.POST("/update/apply", h.Apply)
	g.POST("/update/cancel", h.Cancel)
	g.GET("/update/status", h.Status)
}

// Check godoc
// @Summary Check for Krss updates
// @Description 按当前更新通道（稳定版 / 开发版，见 settings 的 update.channel）返回运行版本、最新版本、是否有更新、发布说明与附件，以及自更新能力与拦截原因。
// @Description 限流时返回 429，仓库或 Release 不存在时返回 404，其余失败返回 502。
// @Tags update
// @Produce json
// @Success 200 {object} service.UpdateInfo
// @Failure 404 {object} errorResponse
// @Failure 429 {object} errorResponse
// @Failure 502 {object} errorResponse
// @Router /api/update/check [get]
func (h *UpdateHandler) Check(c echo.Context) error {
	ctx := c.Request().Context()

	info, err := h.service.Check(ctx)
	if err != nil {
		// 失败原因（限流/仓库不存在/其它）由 service 分级记录，这里不再重复打一遍 ERROR。
		return writeServiceError(c, err)
	}

	return c.JSON(http.StatusOK, info)
}

// SetChannel godoc
// @Summary Set update channel
// @Description 切换更新通道：stable（稳定版）或 dev（开发版 = 每次推 main 的最新构建）。写入 settings 的 update.channel 并清空检查缓存。
// @Tags update
// @Accept json
// @Produce json
// @Param request body UpdateChannelRequest true "通道"
// @Success 200 {object} map[string]string
// @Failure 400 {object} errorResponse
// @Router /api/update/channel [put]
func (h *UpdateHandler) SetChannel(c echo.Context) error {
	var req UpdateChannelRequest
	if err := c.Bind(&req); err != nil {
		return Error(c, http.StatusBadRequest, "invalid request")
	}
	if err := h.service.SetChannel(c.Request().Context(), req.Channel); err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]string{"channel": req.Channel})
}

// Apply godoc
// @Summary Apply an update
// @Description 开始安装当前通道的最新版本（只允许比当前更新，不提供降级）：下载 → 校验 → 解包 → 自检 → 备份 → 切换 → 重启。异步执行，进度查 GET /api/update/status。
// @Description 请求体 useProxy=true 时强制通过设置里已启用的全局代理完成 manifest 拉取与更新包下载（绕开智能档直连判定）；未启用代理返回 409 update blocked: proxy_unavailable。
// @Description 非容器托管模式返回 409 update not managed；已有更新进行中返回 409；已是最新或目标更旧返回 409 up_to_date；被 schema/资产拦截返回 409 原因码。
// @Tags update
// @Accept json
// @Produce json
// @Param request body UpdateApplyRequest false "选项"
// @Success 202 {object} map[string]string
// @Failure 400 {object} errorResponse
// @Failure 409 {object} errorResponse
// @Failure 502 {object} errorResponse
// @Router /api/update/apply [post]
func (h *UpdateHandler) Apply(c echo.Context) error {
	var req UpdateApplyRequest
	if c.Request().Body != nil && c.Request().ContentLength != 0 {
		if err := c.Bind(&req); err != nil {
			return Error(c, http.StatusBadRequest, "invalid request")
		}
	}
	if err := h.service.Apply(c.Request().Context(), service.UpdateApplyOptions{UseProxy: req.UseProxy}); err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusAccepted, map[string]string{"status": "started"})
}

// Cancel godoc
// @Summary Cancel an update
// @Description 取消正在进行的更新（仅 downloading 下载阶段有效）；取消后状态回到 idle。
// @Description 没有进行中的更新返回 409 no update in progress；已进入校验/解包/备份/切换/重启阶段返回 409 update cancel too late。
// @Tags update
// @Produce json
// @Success 202 {object} map[string]string
// @Failure 409 {object} errorResponse
// @Router /api/update/cancel [post]
func (h *UpdateHandler) Cancel(c echo.Context) error {
	if err := h.service.Cancel(c.Request().Context()); err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusAccepted, map[string]string{"status": "cancelling"})
}

// Status godoc
// @Summary Get update status
// @Description 返回更新器当前阶段（idle/downloading/verifying/extracting/backing_up/switching/restarting/failed）、进度、错误、上次更新结果（ok / rolled_back）以及全局代理是否可用（proxyAvailable，供「使用代理下载」开关判断）。
// @Tags update
// @Produce json
// @Success 200 {object} service.UpdateStatus
// @Router /api/update/status [get]
func (h *UpdateHandler) Status(c echo.Context) error {
	st, err := h.service.Status(c.Request().Context())
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, st)
}
