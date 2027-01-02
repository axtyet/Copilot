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
	Cookie string            `json:"cookie"`
	Label  string            `json:"label"`
	Fields map[string]string `json:"fields"`
}

type siteCredentialFieldsRequest struct {
	Values map[string]string `json:"values"`
}

// favoriteCredentialAccounts 站点凭证库的账号视图（收藏弹窗 / 设置→凭证库 / 插件共用）。
// 路由沿用旧 /api/site-credentials/:site，前端收藏弹窗接口形状不变。
type favoriteCredentialAccounts interface {
	GetCredentialView(ctx context.Context, site string) (service.FavoriteCredentialView, error)
	SaveSiteCookie(ctx context.Context, site, label, cookie string) (service.FavoriteCookieAccount, error)
	DeleteSiteCookieAccount(ctx context.Context, site, accountID string) error
	LogoutSiteCookieAccounts(ctx context.Context, site string) error
	ListCredentialLibrary(ctx context.Context) (service.CredentialLibraryView, error)
	SetPrimaryCredentialAccount(ctx context.Context, site, accountID string) error
	UpdateSiteCredentialAccountFields(ctx context.Context, site, accountID string, values map[string]string) (service.FavoriteCookieAccount, error)
	SaveCredentialFields(ctx context.Context, site, label, source string, fields map[string]string) (service.FavoriteCookieAccount, error)
}

// SiteCredentialHandler 站点凭证库的账号接口：
//   - 收藏弹窗：GET/PUT /api/site-credentials/:site、DELETE 账号；
//   - 设置 → 凭证库页：GET /api/credential-library、PUT 默认账号。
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
	g.PUT("/site-credentials/:site/accounts/:accountId/primary", h.SetPrimaryAccount)
	g.PUT("/site-credentials/:site/accounts/:accountId/fields", h.UpdateAccountFields)
	g.GET("/credential-library", h.Library)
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
	// fields 非空：走通用字段表（token/apiKey 等非 cookie 凭证）；过滤后为空等价退出。
	// fields 缺省/为空：完全保持旧 cookie 行为。
	if len(req.Fields) > 0 {
		if _, err := h.service.SaveCredentialFields(ctx, site, req.Label, "", req.Fields); err != nil {
			if errors.Is(err, service.ErrUnsupportedCredentialSite) {
				return Error(c, http.StatusBadRequest, err.Error())
			}
			return Error(c, http.StatusInternalServerError, "保存站点凭证失败")
		}
	} else if strings.TrimSpace(req.Cookie) == "" {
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

// SetPrimaryAccount 切换某站点默认账号（PUT /api/site-credentials/:site/accounts/:accountId/primary）。
func (h *SiteCredentialHandler) SetPrimaryAccount(c echo.Context) error {
	ctx := c.Request().Context()
	site := c.Param("site")
	accountID := strings.TrimSpace(c.Param("accountId"))
	if accountID == "" {
		return Error(c, http.StatusBadRequest, "账号 id 不合法")
	}
	if err := h.service.SetPrimaryCredentialAccount(ctx, site, accountID); err != nil {
		return Error(c, http.StatusBadRequest, err.Error())
	}
	cred, err := h.service.GetCredentialView(ctx, site)
	if err != nil {
		return Error(c, http.StatusInternalServerError, "读取站点凭证失败")
	}
	return c.JSON(http.StatusOK, cred)
}

// UpdateAccountFields 凭证库页替换/清除某个账号的字段（PUT /api/site-credentials/:site/accounts/:accountId/fields）。
// 空字符串 = 清除该字段；清除最后一个字段会删除账号。响应不回传任何明文值。
func (h *SiteCredentialHandler) UpdateAccountFields(c echo.Context) error {
	ctx := c.Request().Context()
	site := strings.TrimSpace(c.Param("site"))
	accountID := strings.TrimSpace(c.Param("accountId"))
	if site == "" || accountID == "" {
		return Error(c, http.StatusBadRequest, "账号 id 不合法")
	}
	var req siteCredentialFieldsRequest
	if err := c.Bind(&req); err != nil || len(req.Values) == 0 {
		return Error(c, http.StatusBadRequest, "请求格式不正确")
	}
	if _, err := h.service.UpdateSiteCredentialAccountFields(ctx, site, accountID, req.Values); err != nil {
		return Error(c, http.StatusBadRequest, err.Error())
	}
	view, err := h.service.ListCredentialLibrary(ctx)
	if err != nil {
		return Error(c, http.StatusInternalServerError, "读取凭证库失败")
	}
	if view.Sites == nil {
		view.Sites = []service.CredentialLibrarySite{}
	}
	return c.JSON(http.StatusOK, view)
}

// Library 设置 → 凭证库页：按站点分组的全部已保存账号（不含明文 cookie）。
func (h *SiteCredentialHandler) Library(c echo.Context) error {
	view, err := h.service.ListCredentialLibrary(c.Request().Context())
	if err != nil {
		return Error(c, http.StatusInternalServerError, "读取凭证库失败")
	}
	if view.Sites == nil {
		view.Sites = []service.CredentialLibrarySite{}
	}
	return c.JSON(http.StatusOK, view)
}
