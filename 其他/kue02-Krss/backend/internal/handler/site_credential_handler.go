package handler

import (
	"context"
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

// favoriteCredentialAccounts 收藏模块的站点登录账号视图（账号列表/主账号标记归收藏模型）。
// 路由沿用旧 /api/site-credentials/:site，前端收藏弹窗接口形状不变。
type favoriteCredentialAccounts interface {
	GetCredentialView(ctx context.Context, site string) (service.FavoriteCredentialView, error)
	SaveSiteCookie(ctx context.Context, site, label, cookie string) (service.FavoriteCookieAccount, error)
	DeleteSiteCookieAccount(ctx context.Context, site, accountID string) error
	LogoutSiteCookieAccounts(ctx context.Context, site string) error
}

// SiteCredentialHandler 收藏弹窗用的站点登录账号接口。
// 凭证字段（cookie 等）落在统一凭证层供插件/播放器共享；账号列表与主账号标记归收藏模块自有模型。
type SiteCredentialHandler struct {
	service favoriteCredentialAccounts
}

func NewSiteCredentialHandler(creds favoriteCredentialAccounts) *SiteCredentialHandler {
	return &SiteCredentialHandler{service: creds}
}

func (h *SiteCredentialHandler) RegisterRoutes(g *echo.Group) {
	g.GET("/site-credentials/:site", h.Get)
	g.PUT("/site-credentials/:site", h.Set)
	g.DELETE("/site-credentials/:site/accounts/:accountId", h.DeleteAccount)
}

func (h *SiteCredentialHandler) Get(c echo.Context) error {
	cred, err := h.service.GetCredentialView(c.Request().Context(), c.Param("site"))
	if err != nil {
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
		if err := h.service.LogoutSiteCookieAccounts(ctx, site); err != nil {
			return Error(c, http.StatusInternalServerError, "保存站点凭证失败")
		}
	} else if _, err := h.service.SaveSiteCookie(ctx, site, req.Label, req.Cookie); err != nil {
		if errors.Is(err, service.ErrUnsupportedCredentialSite) {
			return Error(c, http.StatusBadRequest, err.Error())
		}
		return Error(c, http.StatusInternalServerError, "保存站点凭证失败")
	}
	cred, err := h.service.GetCredentialView(ctx, site)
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
	if err := h.service.DeleteSiteCookieAccount(ctx, site, accountID); err != nil {
		return Error(c, http.StatusBadRequest, err.Error())
	}
	cred, err := h.service.GetCredentialView(ctx, site)
	if err != nil {
		return Error(c, http.StatusInternalServerError, "读取站点凭证失败")
	}
	return c.JSON(http.StatusOK, cred)
}
