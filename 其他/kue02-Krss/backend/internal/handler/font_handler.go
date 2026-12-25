package handler

import (
	"errors"
	"net/http"

	"github.com/labstack/echo/v4"

	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

// FontHandler 暴露自托管字体的读取（公开静态资源）与管理（受保护）接口。
type FontHandler struct {
	fontService service.FontService
}

func NewFontHandler(fontService service.FontService) *FontHandler {
	return &FontHandler{fontService: fontService}
}

type fontListResponse struct {
	Fonts []service.LocalFont `json:"fonts"`
}

// RegisterRoutes 注册公开的字体文件路由（与 /icons 一致，不带 JWT）。
// 浏览器加载 @font-face 不会自动带 Authorization 头，只能走公开路由（版本化不可变 URL）。
func (h *FontHandler) RegisterRoutes(e *echo.Echo) {
	e.GET("/fonts/:filename", h.GetFont)
}

// RegisterAPIRoutes 注册受保护的字体管理接口。
func (h *FontHandler) RegisterAPIRoutes(g *echo.Group) {
	g.GET("/fonts", h.ListFonts)
	g.POST("/fonts", h.UploadFont)
	g.DELETE("/fonts/:id", h.DeleteFont)
}

// @Summary 列出已安装的自托管字体
// @Tags fonts
// @Produce json
// @Success 200 {object} fontListResponse
// @Router /fonts [get]
func (h *FontHandler) ListFonts(c echo.Context) error {
	fonts, err := h.fontService.List()
	if err != nil {
		logger.Error("字体列表读取失败", "module", "handler", "action", "list", "resource", "font", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}
	return c.JSON(http.StatusOK, fontListResponse{Fonts: fonts})
}

// GetFont 返回字体文件本身，带一年不可变缓存（id 即文件名，重名靠拒绝覆盖保证不变）。
func (h *FontHandler) GetFont(c echo.Context) error {
	filename := c.Param("filename")
	fullPath, err := h.fontService.GetPath(filename)
	if err != nil {
		return c.NoContent(http.StatusNotFound)
	}
	c.Response().Header().Set("Content-Type", service.FontContentType(fullPath))
	c.Response().Header().Set("Cache-Control", "public, max-age=31536000, immutable")
	return c.File(fullPath)
}

// UploadFont 接收一个 multipart 字段 "file"，落盘到字体目录并返回新字体描述。
// @Summary 上传自托管字体
// @Tags fonts
// @Accept multipart/form-data
// @Produce json
// @Success 201 {object} service.LocalFont
// @Router /fonts [post]
func (h *FontHandler) UploadFont(c echo.Context) error {
	fh, err := c.FormFile("file")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "缺少 file 字段"})
	}
	src, err := fh.Open()
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
	}
	defer src.Close()

	font, err := h.fontService.Save(fh.Filename, src)
	if err != nil {
		switch {
		case errors.Is(err, service.ErrFontTooLarge):
			return c.JSON(http.StatusRequestEntityTooLarge, errorResponse{Error: err.Error()})
		case errors.Is(err, service.ErrFontExists):
			return c.JSON(http.StatusConflict, errorResponse{Error: err.Error()})
		case errors.Is(err, service.ErrFontUnsupported), errors.Is(err, service.ErrFontBadName):
			return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
		default:
			logger.Error("字体上传失败", "module", "handler", "action", "upload", "resource", "font", "result", "failed", "error", err)
			return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
		}
	}
	logger.Info("字体已上传", "module", "handler", "action", "upload", "resource", "font", "result", "ok", "name", font.Name, "size", font.Size)
	return c.JSON(http.StatusCreated, font)
}

// DeleteFont 删除一个自托管字体。id 为存储文件名。
// @Summary 删除自托管字体
// @Tags fonts
// @Produce json
// @Success 204
// @Router /fonts/{id} [delete]
func (h *FontHandler) DeleteFont(c echo.Context) error {
	id := c.Param("id")
	err := h.fontService.Delete(id)
	if err != nil {
		if errors.Is(err, service.ErrFontNotFound) {
			return c.JSON(http.StatusNotFound, errorResponse{Error: err.Error()})
		}
		logger.Error("字体删除失败", "module", "handler", "action", "delete", "resource", "font", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}
	logger.Info("字体已删除", "module", "handler", "action", "delete", "resource", "font", "result", "ok", "id", id)
	return c.NoContent(http.StatusNoContent)
}
