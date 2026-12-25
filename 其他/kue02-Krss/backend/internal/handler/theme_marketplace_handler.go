package handler

import (
	"errors"
	"net/http"
	"strconv"

	"github.com/labstack/echo/v4"

	"krss/backend/internal/service"
)

// ThemeMarketplaceHandler VS Code Marketplace 主题「搜索 + 导入」接口层（只取配色）。
type ThemeMarketplaceHandler struct {
	service *service.ThemeMarketplaceService
}

func NewThemeMarketplaceHandler(svc *service.ThemeMarketplaceService) *ThemeMarketplaceHandler {
	return &ThemeMarketplaceHandler{service: svc}
}

func (h *ThemeMarketplaceHandler) RegisterRoutes(g *echo.Group) {
	g.GET("/theme/marketplace/search", h.Search)
	g.POST("/theme/marketplace/import", h.Import)
}

// themeSearchResponse 搜索结果包一层，便于以后加分页/游标。
type themeSearchResponse struct {
	Themes []service.ThemeSearchItem `json:"themes"`
}

// themeImportRequest 导入入参。
type themeImportRequest struct {
	ID string `json:"id"`
}

// Search godoc
// @Summary Search VS Code Marketplace themes
// @Description 在 Marketplace 的 Themes 类目下搜索配色主题（自动过滤文件/产品图标类主题）。q 为空返回最热门的一批；limit 默认 20，夹在 1..40。
// @Tags theme
// @Produce json
// @Param q query string false "搜索关键字"
// @Param limit query int false "返回条数（默认 20，最大 40）"
// @Success 200 {object} themeSearchResponse
// @Failure 502 {object} errorResponse
// @Router /theme/marketplace/search [get]
func (h *ThemeMarketplaceHandler) Search(c echo.Context) error {
	limit, _ := strconv.Atoi(c.QueryParam("limit"))

	items, err := h.service.Search(c.Request().Context(), c.QueryParam("q"), limit)
	if err != nil {
		return writeThemeMarketplaceError(c, err)
	}

	return c.JSON(http.StatusOK, themeSearchResponse{Themes: items})
}

// Import godoc
// @Summary Import a VS Code Marketplace theme
// @Description 下载指定扩展（publisher.extension）的最新 vsix，解析 package.json 的 contributes.themes，返回每个主题的 label / uiTheme / 是否 include / 主题 JSON 原文。只取配色，不执行任何主题代码。
// @Tags theme
// @Accept json
// @Produce json
// @Param request body themeImportRequest true "扩展 id，形如 publisher.extension"
// @Success 200 {object} service.ThemeImportResult
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Failure 502 {object} errorResponse
// @Router /theme/marketplace/import [post]
func (h *ThemeMarketplaceHandler) Import(c echo.Context) error {
	var req themeImportRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request body"})
	}

	result, err := h.service.Import(c.Request().Context(), req.ID)
	if err != nil {
		return writeThemeMarketplaceError(c, err)
	}

	return c.JSON(http.StatusOK, result)
}

// writeThemeMarketplaceError 把 service 的分级错误映射成 HTTP 状态码。
func writeThemeMarketplaceError(c echo.Context, err error) error {
	switch {
	case errors.Is(err, service.ErrInvalid):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: "theme extension not found"})
	default:
		// 上游请求失败 / 解包失败统一 502（网关类故障）。
		return c.JSON(http.StatusBadGateway, errorResponse{Error: "theme marketplace request failed"})
	}
}
