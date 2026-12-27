package handler

import (
	"errors"
	"net/http"
	"strconv"
	"time"

	"github.com/labstack/echo/v4"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

// 域名级代理规则（代理作用域 · 迁移 45）的接口层。
// GET/POST /api/proxy/rules，PUT/DELETE /api/proxy/rules/:id。
// 所有返回的 config 密码一律掩码（与订阅/文件夹覆盖同一套）。
type ProxyRuleHandler struct {
	rules service.ProxyRuleService
}

func NewProxyRuleHandler(rules service.ProxyRuleService) *ProxyRuleHandler {
	return &ProxyRuleHandler{rules: rules}
}

func (h *ProxyRuleHandler) RegisterRoutes(g *echo.Group) {
	g.GET("/proxy/rules", h.List)
	g.POST("/proxy/rules", h.Create)
	g.PUT("/proxy/rules/:id", h.Update)
	g.DELETE("/proxy/rules/:id", h.Delete)
}

type proxyRuleResponse struct {
	// ID 用字符串返回：snowflake 是 18~19 位 int64，超出 JS Number 的安全整数范围，
	// 直接给 number 会让前端四舍五入后拿错 ID（PUT/DELETE 404）。与订阅/条目同一约定。
	ID        string                     `json:"id"`
	Pattern   string                     `json:"pattern"`
	Mode      string                     `json:"mode"`
	Config    *model.ProxyOverrideConfig `json:"config,omitempty"`
	Enabled   bool                       `json:"enabled"`
	SortOrder int64                      `json:"sortOrder"`
	CreatedAt string                     `json:"createdAt"`
	UpdatedAt string                     `json:"updatedAt"`
}

// List godoc
// @Summary List proxy domain rules
// @Tags proxy
// @Produce json
// @Success 200 {array} proxyRuleResponse
// @Router /proxy/rules [get]
func (h *ProxyRuleHandler) List(c echo.Context) error {
	rules, err := h.rules.List(c.Request().Context())
	if err != nil {
		logger.Error("proxy rule list failed", "module", "handler", "action", "list", "resource", "proxy-rule", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to list proxy rules"})
	}
	out := make([]proxyRuleResponse, 0, len(rules))
	for _, rule := range rules {
		out = append(out, toProxyRuleResponse(rule))
	}
	return c.JSON(http.StatusOK, out)
}

// Create godoc
// @Summary Create a proxy domain rule
// @Tags proxy
// @Accept json
// @Produce json
// @Success 201 {object} proxyRuleResponse
// @Router /proxy/rules [post]
func (h *ProxyRuleHandler) Create(c echo.Context) error {
	var input service.ProxyRuleInput
	if err := c.Bind(&input); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request body"})
	}
	rule, err := h.rules.Create(c.Request().Context(), input)
	if err != nil {
		return proxyRuleErrorResponse(c, err)
	}
	return c.JSON(http.StatusCreated, toProxyRuleResponse(rule))
}

// Update godoc
// @Summary Update a proxy domain rule
// @Tags proxy
// @Accept json
// @Produce json
// @Success 200 {object} proxyRuleResponse
// @Router /proxy/rules/{id} [put]
func (h *ProxyRuleHandler) Update(c echo.Context) error {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid rule id"})
	}
	var input service.ProxyRuleInput
	if err := c.Bind(&input); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request body"})
	}
	rule, err := h.rules.Update(c.Request().Context(), id, input)
	if err != nil {
		return proxyRuleErrorResponse(c, err)
	}
	return c.JSON(http.StatusOK, toProxyRuleResponse(rule))
}

// Delete godoc
// @Summary Delete a proxy domain rule
// @Tags proxy
// @Produce json
// @Success 204
// @Router /proxy/rules/{id} [delete]
func (h *ProxyRuleHandler) Delete(c echo.Context) error {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid rule id"})
	}
	if err := h.rules.Delete(c.Request().Context(), id); err != nil {
		if errors.Is(err, repository.ErrNotFound) {
			return c.JSON(http.StatusNotFound, errorResponse{Error: "proxy rule not found"})
		}
		logger.Error("proxy rule delete failed", "module", "handler", "action", "delete", "resource", "proxy-rule", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to delete proxy rule"})
	}
	return c.NoContent(http.StatusNoContent)
}

func proxyRuleErrorResponse(c echo.Context, err error) error {
	switch {
	case errors.Is(err, service.ErrInvalidRulePattern):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid pattern: use host or *.example.com"})
	case errors.Is(err, service.ErrInvalidRuleMode):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "mode must be direct, proxy or smart"})
	case errors.Is(err, service.ErrInvalidRuleConfig):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid proxy config"})
	case errors.Is(err, service.ErrConflict):
		return c.JSON(http.StatusConflict, errorResponse{Error: "rule pattern already exists"})
	case errors.Is(err, repository.ErrNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: "proxy rule not found"})
	default:
		logger.Error("proxy rule write failed", "module", "handler", "action", "write", "resource", "proxy-rule", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to save proxy rule"})
	}
}

func toProxyRuleResponse(rule model.ProxyRule) proxyRuleResponse {
	return proxyRuleResponse{
		ID:        strconv.FormatInt(rule.ID, 10),
		Pattern:   rule.Pattern,
		Mode:      rule.Mode,
		Config:    service.MaskedProxyConfig(rule.Config),
		Enabled:   rule.Enabled,
		SortOrder: rule.SortOrder,
		CreatedAt: rule.CreatedAt.Format(time.RFC3339),
		UpdatedAt: rule.UpdatedAt.Format(time.RFC3339),
	}
}
