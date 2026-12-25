package handler

import (
	"context"
	"errors"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/labstack/echo/v4"

	"krss/backend/internal/repository"
	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

// 阅读判定（阅读判定层 v1）handler 边界：画像读写、只读判定标签、后台异步重判。
const (
	decisionLabelBatchLimit = 200
	decisionRescoreDflt     = 200
	decisionRescoreMax      = 2000
	profileLearnBgTimeout   = 60 * time.Second
)

// AIDecisionHandler 阅读判定层 v1：阅读画像设置 + 判定标签只读 + 手动重判触发。
type AIDecisionHandler struct {
	profiles service.SettingsService
	repo     repository.EntryAIDecisionRepository
	scorer   service.ReadingDecisionScorer
	// learner 行为偏好归纳（推荐视图 v1 · P）；rescore 入队前 best-effort 调一次，可空。
	learner service.ProfileLearner
}

// NewAIDecisionHandler 建阅读判定 handler。
func NewAIDecisionHandler(profiles service.SettingsService, repo repository.EntryAIDecisionRepository, scorer service.ReadingDecisionScorer) *AIDecisionHandler {
	return &AIDecisionHandler{profiles: profiles, repo: repo, scorer: scorer}
}

// SetProfileLearner 装配行为偏好归纳器（rescore 自动学习用），返回自身便于链式装配。
func (h *AIDecisionHandler) SetProfileLearner(learner service.ProfileLearner) *AIDecisionHandler {
	h.learner = learner
	return h
}

// RegisterRoutes 注册阅读判定相关端点（挂在 /api 组下）。
func (h *AIDecisionHandler) RegisterRoutes(g *echo.Group) {
	g.GET("/ai/reading-profile", h.GetProfile)
	g.POST("/ai/reading-profile/learn", h.LearnProfile)
	g.DELETE("/ai/reading-profile/learned", h.ClearLearned)
	g.GET("/ai/decision/labels", h.GetLabels)
	g.POST("/ai/decision/rescore", h.Rescore)
}

// readingProfileResponse 自动生成的阅读画像返回结构（唯一画像来源 = learned）。
type readingProfileResponse struct {
	Learned   string `json:"learned,omitempty"`
	LearnedAt string `json:"learnedAt,omitempty"`
}

// decisionLabelItem 单条判定标签（未判定的条目不返回）。
type decisionLabelItem struct {
	EntryID    string  `json:"entryId"`
	Want       float64 `json:"want"`
	SkipProb   float64 `json:"skipProb"`
	Confidence float64 `json:"confidence"`
}

// decisionLabelsResponse 标签批量返回。
type decisionLabelsResponse struct {
	Items []decisionLabelItem `json:"items"`
}

// learnProfileResponse 行为偏好归纳返回结构。
type learnProfileResponse struct {
	Learned   string `json:"learned"`
	LearnedAt string `json:"learnedAt"`
	Positive  int    `json:"positive"`
	Negative  int    `json:"negative"`
}

// clearLearnedResponse 清空行为偏好返回结构。
type clearLearnedResponse struct {
	Learned   string `json:"learned"`
	LearnedAt string `json:"learnedAt"`
}

// decisionRescoreRequest 手动重判入参（body 可省）。
type decisionRescoreRequest struct {
	Limit int `json:"limit"`
}

// decisionRescoreResponse 重判返回：queued 为实际启动后台队列的条数。
type decisionRescoreResponse struct {
	Queued int `json:"queued"`
}

// GetProfile 读自动生成的阅读画像；未学习时 learned / learnedAt 为空。
// @Summary Get reading profile
// @Description Return the auto-generated reading profile (learned / learnedAt), empty when unset.
// @Tags ai
// @Produce json
// @Success 200 {object} readingProfileResponse
// @Failure 500 {object} errorResponse
// @Router /ai/reading-profile [get]
func (h *AIDecisionHandler) GetProfile(c echo.Context) error {
	profile, err := h.profiles.GetReadingProfile(c.Request().Context())
	if err != nil {
		logger.Warn("reading profile get failed", "module", "handler", "action", "load", "resource", "reading_profile", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}
	return c.JSON(http.StatusOK, readingProfileResponse{
		Learned:   profile.Learned,
		LearnedAt: profile.LearnedAt,
	})
}

// LearnProfile 从最近阅读行为归纳「想看 / 不想看」两面画像，写入 learned 段（失败不动旧值）。
// @Summary Learn reading profile from behavior
// @Description Summarize preferences from recent feedback into the learned profile segment; failures leave the old value untouched.
// @Tags ai
// @Produce json
// @Success 200 {object} learnProfileResponse
// @Failure 400 {object} errorResponse
// @Failure 500 {object} errorResponse
// @Router /ai/reading-profile/learn [post]
func (h *AIDecisionHandler) LearnProfile(c echo.Context) error {
	if h.learner == nil {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "profile learner unavailable"})
	}
	result, err := h.learner.LearnReadingProfileNow(c.Request().Context())
	if err != nil {
		if errors.Is(err, service.ErrInvalid) {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "no feedback samples to learn from"})
		}
		logger.Warn("reading profile learn failed", "module", "handler", "action", "learn", "resource", "reading_profile", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}
	return c.JSON(http.StatusOK, learnProfileResponse{
		Learned:   result.Learned,
		LearnedAt: result.LearnedAt,
		Positive:  result.Positive,
		Negative:  result.Negative,
	})
}

// ClearLearned 清空行为学到的偏好与时间戳。
// @Summary Clear learned profile
// @Description Remove the behavior-learned preference segment and its timestamp.
// @Tags ai
// @Produce json
// @Success 200 {object} clearLearnedResponse
// @Failure 500 {object} errorResponse
// @Router /ai/reading-profile/learned [delete]
func (h *AIDecisionHandler) ClearLearned(c echo.Context) error {
	if err := h.profiles.ClearReadingProfileLearned(c.Request().Context()); err != nil {
		logger.Warn("reading profile clear learned failed", "module", "handler", "action", "delete", "resource", "reading_profile", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}
	return c.JSON(http.StatusOK, clearLearnedResponse{Learned: "", LearnedAt: ""})
}

// GetLabels 只读地取已落库的判定标签（不触发判定）；未判定的条目不返回。
// @Summary Get cached reading decision labels
// @Description Return persisted reading decision labels for the given entries without triggering judging. Undecided entries are omitted.
// @Tags ai
// @Produce json
// @Param entryIds query string true "Comma-separated entry IDs (max 200)"
// @Success 200 {object} decisionLabelsResponse
// @Failure 400 {object} errorResponse
// @Router /ai/decision/labels [get]
func (h *AIDecisionHandler) GetLabels(c echo.Context) error {
	raw := strings.TrimSpace(c.QueryParam("entryIds"))
	if raw == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "entryIds is required"})
	}
	ids := make([]int64, 0, decisionLabelBatchLimit)
	for _, part := range strings.Split(raw, ",") {
		id, err := strconv.ParseInt(strings.TrimSpace(part), 10, 64)
		if err != nil || id <= 0 {
			continue
		}
		ids = append(ids, id)
		if len(ids) >= decisionLabelBatchLimit {
			break
		}
	}
	if len(ids) == 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entryIds"})
	}

	cached, err := h.repo.GetByEntryIDs(c.Request().Context(), ids)
	if err != nil {
		logger.Warn("reading decision labels get failed", "module", "handler", "action", "list", "resource", "entry_ai_decision", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}

	// 按入参 id 升序输出，保证接口契约不依赖仓储返回顺序。
	sortedIDs := make([]int64, 0, len(cached))
	for id := range cached {
		sortedIDs = append(sortedIDs, id)
	}
	sort.Slice(sortedIDs, func(i, j int) bool { return sortedIDs[i] < sortedIDs[j] })

	items := make([]decisionLabelItem, 0, len(cached))
	for _, id := range sortedIDs {
		d := cached[id]
		items = append(items, decisionLabelItem{
			EntryID:    strconv.FormatInt(id, 10),
			Want:       d.Want,
			SkipProb:   d.SkipProb,
			Confidence: d.Confidence,
		})
	}
	return c.JSON(http.StatusOK, decisionLabelsResponse{Items: items})
}

// Rescore 后台异步重判「未判定或画像过期」的条目；立即返回启动队列条数。
// @Summary Rescore undecided or stale entries
// @Description Start a background pass that re-judges entries with no decision or a stale profile hash. Returns the number queued immediately.
// @Tags ai
// @Accept json
// @Produce json
// @Param request body decisionRescoreRequest false "Limit (default 200, max 2000)"
// @Success 200 {object} decisionRescoreResponse
// @Failure 400 {object} errorResponse
// @Router /ai/decision/rescore [post]
func (h *AIDecisionHandler) Rescore(c echo.Context) error {
	var req decisionRescoreRequest
	if err := c.Bind(&req); err != nil {
		req.Limit = 0
	}
	if req.Limit < 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid limit"})
	}
	limit := req.Limit
	if limit <= 0 {
		limit = decisionRescoreDflt
	}
	if limit > decisionRescoreMax {
		limit = decisionRescoreMax
	}

	// 入队前 best-effort 触发一次行为偏好归纳：放后台异步跑，模型慢/失败都不阻塞重判队列。
	if h.learner != nil {
		bgCtx, cancel := context.WithTimeout(context.WithoutCancel(c.Request().Context()), profileLearnBgTimeout)
		go func() {
			defer cancel()
			if _, err := h.learner.LearnReadingProfile(bgCtx); err != nil {
				logger.Warn("auto learn reading profile before rescore failed", "module", "handler", "action", "learn", "resource", "reading_profile", "result", "failed", "error", err)
			}
		}()
	}

	queued := h.scorer.RescoreAsync(c.Request().Context(), limit)
	return c.JSON(http.StatusOK, decisionRescoreResponse{Queued: queued})
}
