// 远程访问（Cloudflare 隧道 / Tailscale）清单接口。

package handler

import (
	"net/http"

	"github.com/labstack/echo/v4"

	"krss/backend/internal/service"
)

// RemoteAccess godoc
// @Summary 远程访问插件清单
// @Description 聚合所有声明 remote.access 的插件及其隧道状态；单条调用超时 / 失败 / panic 只把该条降级为 error，不阻塞其它插件。Message / Endpoints 由插件保证不含凭据。
// @Tags plugins
// @Produce json
// @Success 200 {object} service.RemoteAccessListResult
// @Router /remote-access [get]
func (h *PluginHandler) RemoteAccess(c echo.Context) error {
	result, err := h.service.RemoteAccessList(c.Request().Context())
	if err != nil {
		return writeServiceError(c, err)
	}
	// body 显式标注契约类型（swag 注解按 service 包名解析；字段名冻结见 service.RemoteAccessListResult）。
	body := service.RemoteAccessListResult(result)
	return c.JSON(http.StatusOK, body)
}
