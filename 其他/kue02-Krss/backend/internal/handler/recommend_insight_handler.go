package handler

import (
	"net/http"
	"strconv"

	"github.com/labstack/echo/v4"

	"krss/backend/internal/service"
)

// RecommendInsightHandler 推荐极简化后的只读诊断 + 少看约束 + 外部记忆状态接口。
// 旧的规则建议 / 影子规则 / 推荐简报接口已随推荐极简化一并移除（契约 §1）。
type RecommendInsightHandler struct {
	recommend   service.RecommendService
	constraints service.RecommendConstraintsService
	memory      service.ExternalMemoryService
	providers   service.ProviderService
}

// NewRecommendInsightHandler 装配推荐相关 handler；各依赖可为 nil（对应能力降级为 503/空）。
func NewRecommendInsightHandler(
	recommend service.RecommendService,
	constraints service.RecommendConstraintsService,
	memory service.ExternalMemoryService,
	providers service.ProviderService,
) *RecommendInsightHandler {
	return &RecommendInsightHandler{
		recommend:   recommend,
		constraints: constraints,
		memory:      memory,
		providers:   providers,
	}
}

// RegisterRoutes 注册推荐相关路由。
func (h *RecommendInsightHandler) RegisterRoutes(g *echo.Group) {
	g.GET("/recommend/diagnose", h.DiagnoseEntry)
	g.GET("/recommend/constraints", h.ListConstraints)
	g.POST("/recommend/constraints", h.CreateConstraint)
	g.DELETE("/recommend/constraints/:id", h.RevokeConstraint)
	g.GET("/recommend/entries/:entryId/feedback-options", h.FeedbackOptions)
	g.GET("/recommend/memory/status", h.MemoryStatus)
	g.POST("/recommend/memory/refresh", h.MemoryRefresh)
	g.DELETE("/plugins/providers/:kind", h.ClearProvider)
}

// DiagnoseEntry 返回单条条目打分诊断（契约 §8）。
// @Summary Recommend entry diagnose
// @Description Return the scoring diagnosis for a single entry (read-only; no profile/feedback/cache writes).
// @Tags recommend
// @Produce json
// @Param entryId query string true "Entry ID (snowflake)"
// @Success 200 {object} service.RecommendDiagnosis
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /recommend/diagnose [get]
func (h *RecommendInsightHandler) DiagnoseEntry(c echo.Context) error {
	if h.recommend == nil {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "recommend service unavailable"})
	}
	entryID, err := parseQueryID(c, "entryId")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entry id"})
	}
	diag, err := h.recommend.DiagnoseEntry(c.Request().Context(), entryID)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, diag)
}

// ListConstraints 返回当前生效的少看约束。
// @Summary List recommend constraints
// @Description List active low-priority constraints (soft down-weight ×0.5).
// @Tags recommend
// @Produce json
// @Success 200 {object} object
// @Router /recommend/constraints [get]
func (h *RecommendInsightHandler) ListConstraints(c echo.Context) error {
	if h.constraints == nil {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "constraints unavailable"})
	}
	items, err := h.constraints.List(c.Request().Context())
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"items": items})
}

type createConstraintRequest struct {
	Dimension string `json:"dimension"`
	Value     string `json:"value"`
	Label     string `json:"label"`
}

// CreateConstraint 新增一条少看约束（同 dimension+value 复用并刷新过期时间）。
// @Summary Create recommend constraint
// @Description Add a low-priority constraint; same dimension+value reuses the existing row and refreshes expiry.
// @Tags recommend
// @Accept json
// @Produce json
// @Param request body createConstraintRequest true "Constraint to create"
// @Success 200 {object} service.ConstraintView
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /recommend/constraints [post]
func (h *RecommendInsightHandler) CreateConstraint(c echo.Context) error {
	if h.constraints == nil {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "constraints unavailable"})
	}
	var req createConstraintRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request body"})
	}
	item, err := h.constraints.Create(c.Request().Context(), req.Dimension, req.Value, req.Label)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, item)
}

// RevokeConstraint 撤销一条少看约束。
// @Summary Revoke recommend constraint
// @Description Revoke a constraint by ID.
// @Tags recommend
// @Produce json
// @Param id path int true "Constraint ID"
// @Success 200 {object} object
// @Failure 404 {object} errorResponse
// @Router /recommend/constraints/{id} [delete]
func (h *RecommendInsightHandler) RevokeConstraint(c echo.Context) error {
	if h.constraints == nil {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "constraints unavailable"})
	}
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	if err := h.constraints.Revoke(c.Request().Context(), id); err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"revoked": true})
}

// FeedbackOptions 返回「调整」弹窗可选的订阅 / 作者 / 标签。
// @Summary Feedback options for an entry
// @Description Return selectable feed / author / tags for the "adjust" dialog of an entry.
// @Tags recommend
// @Produce json
// @Param entryId path int true "Entry ID"
// @Success 200 {object} service.FeedbackOptions
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /recommend/entries/{entryId}/feedback-options [get]
func (h *RecommendInsightHandler) FeedbackOptions(c echo.Context) error {
	if h.constraints == nil {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "constraints unavailable"})
	}
	entryID, err := parseIDParam(c, "entryId")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entry id"})
	}
	opts, err := h.constraints.FeedbackOptions(c.Request().Context(), entryID)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, opts)
}

// MemoryStatus 返回外部记忆 Provider 的连接 / 缓存状态。
// @Summary External memory status
// @Description Return connection / cache status of the selected external memory provider.
// @Tags recommend
// @Produce json
// @Success 200 {object} service.ExternalMemoryStatus
// @Router /recommend/memory/status [get]
func (h *RecommendInsightHandler) MemoryStatus(c echo.Context) error {
	if h.memory == nil {
		return c.JSON(http.StatusOK, service.ExternalMemoryStatus{ItemCount: 0})
	}
	return c.JSON(http.StatusOK, h.memory.Status(c.Request().Context()))
}

// MemoryRefresh 强制重新召回外部记忆。
// @Summary Refresh external memory
// @Description Force a fresh recall of external memory, bypassing the TTL cache.
// @Tags recommend
// @Produce json
// @Success 200 {object} service.ExternalMemoryStatus
// @Router /recommend/memory/refresh [post]
func (h *RecommendInsightHandler) MemoryRefresh(c echo.Context) error {
	if h.memory == nil {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "memory unavailable"})
	}
	h.memory.Refresh(c.Request().Context())
	return c.JSON(http.StatusOK, h.memory.Status(c.Request().Context()))
}

// ClearProvider 清除某一类 Provider 的显式选择（回到默认回落）。
// @Summary Clear provider selection
// @Description Clear the explicit provider selection for a given kind, falling back to the default sole-provider behavior.
// @Tags plugins
// @Produce json
// @Param kind path string true "Provider kind"
// @Success 200 {object} object
// @Router /plugins/providers/{kind} [delete]
func (h *RecommendInsightHandler) ClearProvider(c echo.Context) error {
	if h.providers == nil {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "providers unavailable"})
	}
	kind := c.Param("kind")
	if err := h.providers.ClearProviderByKind(c.Request().Context(), kind); err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"cleared": true, "kind": kind})
}

// parseQueryID 解析 query 上的整型 id（诊断等只读接口用 query 传 entryId）。
func parseQueryID(c echo.Context, name string) (int64, error) {
	return strconv.ParseInt(c.QueryParam(name), 10, 64)
}
