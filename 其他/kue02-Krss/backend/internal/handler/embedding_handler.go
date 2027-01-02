package handler

import (
	"net/http"

	"github.com/labstack/echo/v4"

	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

// 语义检索（issue #23）状态 / 重建 / 补全接口。挂在 AIHandler 上（与 ai.* 设置同域），
// 依赖可空：未装配 embedding 服务时全部返回 503，不影响既有测试与启动路径。

// WithEmbedding 装配语义检索服务（可选；nil 时语义检索接口返回 503）。
func (h *AIHandler) WithEmbedding(embedding service.EmbeddingService) *AIHandler {
	h.embedding = embedding
	return h
}

type embeddingBackfillRequest struct {
	// Days 回填范围天数；缺省 / 0 = 用设置里的范围（ai.embedding_scope_days）。
	Days int `json:"days,omitempty"`
	// RetryFailed 同时重试此前失败的条目。
	RetryFailed bool `json:"retryFailed,omitempty"`
}

// EmbeddingStatus 返回语义索引状态（设置页状态卡轮询）。
//
// @Summary Embedding index status
// @Description Semantic index status: configuration, model/dim, embedded/failed/pending counts, rebuild flags
// @Tags ai
// @Produce json
// @Success 200 {object} service.EmbeddingStatus
// @Failure 503 {object} errorResponse
// @Router /ai/embedding/status [get]
func (h *AIHandler) EmbeddingStatus(c echo.Context) error {
	if h.embedding == nil {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "语义检索服务未启用"})
	}
	return c.JSON(http.StatusOK, h.embedding.Status(c.Request().Context()))
}

// EmbeddingRebuild 重建语义索引（换模型 / 维度变化 / 手工修复）。
//
// @Summary Rebuild embedding index
// @Description Probe embedding dimension, recreate the vector table and re-embed entries in scope (async)
// @Tags ai
// @Produce json
// @Success 200 {object} service.EmbeddingRebuildResult
// @Failure 409 {object} similarErrorResponse
// @Failure 503 {object} errorResponse
// @Router /ai/embedding/rebuild [post]
func (h *AIHandler) EmbeddingRebuild(c echo.Context) error {
	if h.embedding == nil {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "语义检索服务未启用"})
	}
	result, err := h.embedding.Rebuild(c.Request().Context())
	if err != nil {
		code := service.EmbeddingErrorReason(err)
		logger.Warn("embedding rebuild failed", "module", "handler", "action", "embedding_rebuild", "result", "failed", "code", code, "error", err)
		status := http.StatusConflict
		if code == "embed_failed" || code == "error" {
			status = http.StatusBadGateway
		}
		return c.JSON(status, similarErrorResponse{Error: err.Error(), Code: code})
	}
	logger.Info("embedding rebuild started", "module", "handler", "action", "embedding_rebuild", "result", "ok", "queued", result.Queued, "dim", result.Dim, "model", result.Model)
	return c.JSON(http.StatusOK, result)
}

// EmbeddingBackfill 补全范围内缺失的条目（可选同时重试失败项）。
//
// @Summary Backfill embedding index
// @Description Enqueue missing entries in scope for embedding (optionally retry failed ones)
// @Tags ai
// @Accept json
// @Produce json
// @Param body body embeddingBackfillRequest false "Backfill options"
// @Success 200 {object} map[string]int
// @Failure 409 {object} similarErrorResponse
// @Failure 503 {object} errorResponse
// @Router /ai/embedding/backfill [post]
func (h *AIHandler) EmbeddingBackfill(c echo.Context) error {
	if h.embedding == nil {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "语义检索服务未启用"})
	}
	var req embeddingBackfillRequest
	if c.Request().ContentLength != 0 {
		if err := c.Bind(&req); err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
		}
	}
	queued, err := h.embedding.Backfill(c.Request().Context(), req.Days, req.RetryFailed)
	if err != nil {
		code := service.EmbeddingErrorReason(err)
		status := http.StatusConflict
		if code == "error" {
			status = http.StatusInternalServerError
		}
		return c.JSON(status, similarErrorResponse{Error: err.Error(), Code: code})
	}
	return c.JSON(http.StatusOK, map[string]int{"queued": queued})
}
