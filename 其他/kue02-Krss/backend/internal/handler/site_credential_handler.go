package handler

import (
	"errors"
	"net/http"
	"strings"

	"github.com/labstack/echo/v4"

	"krss/backend/internal/service"
)

type siteCredentialRequest struct {
	Cookie string `json:"cookie"`
	Label  string `json:"label"`
}

// SiteCredentialHandler 跨功能共享的站点凭证（B站 / 知乎 / X 的 Cookie，支持同站点多账号）。
// 写进这里的 Cookie，收藏同步、评论插件、播放器直链都能直接用。
type SiteCredentialHandler struct {
	service service.SiteCredentialService
}

func NewSiteCredentialHandler(creds service.SiteCredentialService) *SiteCredentialHandler {
	return &SiteCredentialHandler{service: creds}
}

func (h *SiteCredentialHandler) RegisterRoutes(g *echo.Group) {
	g.GET("/site-credentials/:site", h.Get)
	g.PUT("/site-credentials/:site", h.Set)
	g.DELETE("/site-credentials/:site/accounts/:accountId", h.DeleteAccount)
}

func (h *SiteCredentialHandler) Get(c echo.Context) error {
	cred, err := h.service.Get(c.Request().Context(), c.Param("site"))
	if err != nil {
		if errors.Is(err, service.ErrUnsupportedCredentialSite) {
			return Error(c, http.StatusBadRequest, err.Error())
		}
		return Error(c, http.StatusInternalServerError, "读取站点凭证失败")
	}
	return c.JSON(http.StatusOK, cred)
}

func (h *SiteCredentialHandler) Set(c echo.Context) error {
	var req siteCredentialRequest
	if err := c.Bind(&req); err != nil {
		return Error(c, http.StatusBadRequest, "请求格式不正确")
	}
	ctx := c.Request().Context()
	site := c.Param("site")
	if strings.TrimSpace(req.Cookie) == "" {
		if err := h.service.SetCookie(ctx, site, ""); err != nil {
			if errors.Is(err, service.ErrUnsupportedCredentialSite) {
				return Error(c, http.StatusBadRequest, err.Error())
			}
			return Error(c, http.StatusInternalServerError, "保存站点凭证失败")
		}
	} else if _, err := h.service.AddCookie(ctx, site, req.Label, req.Cookie); err != nil {
		if errors.Is(err, service.ErrUnsupportedCredentialSite) {
			return Error(c, http.StatusBadRequest, err.Error())
		}
		return Error(c, http.StatusInternalServerError, "保存站点凭证失败")
	}
	cred, err := h.service.Get(ctx, site)
	if err != nil {
		return Error(c, http.StatusInternalServerError, "读取站点凭证失败")
	}
	return c.JSON(http.StatusOK, cred)
}

func (h *SiteCredentialHandler) DeleteAccount(c echo.Context) error {
	ctx := c.Request().Context()
	site := c.Param("site")
	accountID := strings.TrimSpace(c.Param("accountId"))
	if accountID == "" {
		return Error(c, http.StatusBadRequest, "账号 id 不合法")
	}
	if err := h.service.DeleteCookieAccount(ctx, site, accountID); err != nil {
		if errors.Is(err, service.ErrUnsupportedCredentialSite) {
			return Error(c, http.StatusBadRequest, err.Error())
		}
		return Error(c, http.StatusBadRequest, err.Error())
	}
	cred, err := h.service.Get(ctx, site)
	if err != nil {
		return Error(c, http.StatusInternalServerError, "读取站点凭证失败")
	}
	return c.JSON(http.StatusOK, cred)
}
