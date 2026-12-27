package handler

import (
	"encoding/json"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/labstack/echo/v4"
	"golang.org/x/sync/errgroup"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

// AIQualityHandler 条目 AI 质量打分（issue #12）。
// 计算走 AIService.JudgeQuality（按「质量打分」场景选 TypeSafe / 普通模型），落库走 EntryAIQualityRepository。
// 列表徽章 / 过滤规则接入留待阶段二。
type AIQualityHandler struct {
	service     service.AIService
	qualityRepo repository.EntryAIQualityRepository
	entryRepo   repository.EntryRepository
}

func NewAIQualityHandler(aiService service.AIService, qualityRepo repository.EntryAIQualityRepository, entryRepo repository.EntryRepository) *AIQualityHandler {
	return &AIQualityHandler{service: aiService, qualityRepo: qualityRepo, entryRepo: entryRepo}
}

func (h *AIQualityHandler) RegisterRoutes(g *echo.Group) {
	g.POST("/ai/quality/batch", h.ScoreBatch)
	g.POST("/ai/quality/recent", h.ScoreRecent)
	g.GET("/ai/quality/labels", h.GetLabels)
	g.GET("/ai/quality/history", h.GetHistory)
}

const (
	qualityBatchLimit  = 200
	qualityRecentLimit = 50
	qualityRecentDflt  = 20
	// qualityHistoryDflt 设置页「质量打分预览」一次列出的历史条目数。
	qualityHistoryDflt = 20
)

type qualityBatchRequest struct {
	EntryIDs []string `json:"entryIds"`
}

type qualityRecentRequest struct {
	Limit int `json:"limit"`
}

// qualityItem 返回给前端的单条打分结果。entryId 不重复放进内部值，靠外层 map 的 key 标。
type qualityItem struct {
	Title         string  `json:"title,omitempty"`
	Quality       int     `json:"quality"`
	Category      string  `json:"category"`
	IsAd          bool    `json:"isAd"`
	AdProb        float64 `json:"adProb"`
	IsClickbait   bool    `json:"isClickbait"`
	ClickbaitProb float64 `json:"clickbaitProb"`
	Confidence    float64 `json:"confidence"`
	Model         string  `json:"model"`
	ProviderName  string  `json:"providerName"`
	Error         string  `json:"error,omitempty"`
	// Details 打分明细（各维分/权重/整体档/证据），供前端悬浮展示「为什么是这个分」。
	Details map[string]any `json:"details,omitempty"`
}

type qualityItemsResponse struct {
	Items map[string]qualityItem `json:"items"`
}

// qualityHistoryEntry 设置页预览里的一条历史打分：打分结果 + 条目元信息（标题/所属订阅/打分时间）。
type qualityHistoryEntry struct {
	EntryID  string      `json:"entryId"`
	Entry    qualityItem `json:"entry"`
	FeedID   string      `json:"feedId,omitempty"`
	Feed     string      `json:"feed,omitempty"`
	ScoredAt *time.Time  `json:"scoredAt,omitempty"`
}

type qualityHistoryResponse struct {
	Scored []qualityHistoryEntry `json:"scored"`
}

// qualityDetailKeys 允许下发给前端的 details 字段白名单：去掉体积大且无展示价值的原始 answers/legend。
var qualityDetailKeys = []string{
	"dimensions", "weights", "dimensionsMax", "weighted", "final", "overall",
	"overall_raw", "source", "confidence", "evidence", "reason", "rubric",
	"provider", "fallback", "modelWeighted",
}

func pickQualityDetails(all map[string]any) map[string]any {
	if len(all) == 0 {
		return nil
	}
	out := make(map[string]any, len(qualityDetailKeys))
	for _, k := range qualityDetailKeys {
		if v, ok := all[k]; ok {
			out[k] = v
		}
	}
	// 分类 / 广告 / 标题党是 choice、noul 问题，答案里自带概率与置信度；
	// 从原始 answers 里抽出来，供前端解释「为什么打这个标签」，其余原始答案仍然丢弃。
	if answers, ok := all["answers"].(map[string]any); ok {
		if raw, ok := answers["category"].(map[string]any); ok {
			ev := make(map[string]any, 3)
			for _, k := range []string{"choice", "confidence", "probabilities"} {
				if v, exists := raw[k]; exists {
					ev[k] = v
				}
			}
			if len(ev) > 0 {
				out["categoryEvidence"] = ev
			}
		}
		for answerKey, detailKey := range map[string]string{"is_ad": "adEvidence", "is_clickbait": "clickbaitEvidence"} {
			raw, ok := answers[answerKey].(map[string]any)
			if !ok {
				continue
			}
			ev := make(map[string]any, 2)
			for _, k := range []string{"noul", "confidence"} {
				if v, exists := raw[k]; exists {
					ev[k] = v
				}
			}
			if len(ev) > 0 {
				out[detailKey] = ev
			}
		}
	}
	if len(out) == 0 {
		return nil
	}
	return out
}

func parseQualityDetails(raw string) map[string]any {
	if strings.TrimSpace(raw) == "" {
		return nil
	}
	var all map[string]any
	if err := json.Unmarshal([]byte(raw), &all); err != nil {
		return nil
	}
	return pickQualityDetails(all)
}

// ScoreBatch 对指定条目批量打分并落库。
// @Summary Batch score entry AI quality
// @Description Score the given entries' AI quality and persist the results. Up to 200 entries; one failure does not fail the batch.
// @Tags ai
// @Accept json
// @Produce json
// @Param request body qualityBatchRequest true "Entry IDs"
// @Success 200 {object} qualityItemsResponse
// @Failure 400 {object} errorResponse
// @Router /ai/quality/batch [post]
func (h *AIQualityHandler) ScoreBatch(c echo.Context) error {
	var req qualityBatchRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	if len(req.EntryIDs) == 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "entryIds is required"})
	}
	if len(req.EntryIDs) > qualityBatchLimit {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "too many entryIds (max 200)"})
	}

	items := make(map[string]qualityItem, len(req.EntryIDs))
	// P2-C：并发打分（信号量 6），单条失败不影响整批，结果按输入顺序回填到 map。
	type batchJob struct {
		key   string
		entry model.Entry
		ready bool
		item  qualityItem
	}
	jobs := make([]*batchJob, 0, len(req.EntryIDs))
	for _, raw := range req.EntryIDs {
		entryID, err := strconv.ParseInt(strings.TrimSpace(raw), 10, 64)
		if err != nil || entryID <= 0 {
			continue
		}
		key := strconv.FormatInt(entryID, 10)
		entry, err := h.entryRepo.GetByID(c.Request().Context(), entryID)
		if err != nil {
			jobs = append(jobs, &batchJob{key: key, item: qualityItem{Error: "entry not found"}})
			continue
		}
		jobs = append(jobs, &batchJob{key: key, entry: entry, ready: true})
	}

	var g errgroup.Group
	g.SetLimit(6)
	for _, job := range jobs {
		job := job
		if !job.ready {
			continue
		}
		g.Go(func() error {
			job.item = h.scoreOne(c, job.entry)
			return nil
		})
	}
	// scoreOne 内部已把失败写进 item.Error，不会返回 error，整批永远不中断。
	_ = g.Wait()

	for _, job := range jobs {
		items[job.key] = job.item
	}
	return c.JSON(http.StatusOK, qualityItemsResponse{Items: items})
}

// ScoreRecent 从「已启用自动质量打分」的订阅里取最新入库的 N 条条目逐条打分并落库。
// @Summary Score recent entries' AI quality
// @Description Fetch the most recent entries (default 20, max 50) only from feeds with automatic quality scoring enabled (quality_auto_score=1), score their AI quality and persist the results.
// @Tags ai
// @Accept json
// @Produce json
// @Param request body qualityRecentRequest false "Limit"
// @Success 200 {object} qualityItemsResponse
// @Failure 500 {object} errorResponse
// @Router /ai/quality/recent [post]
func (h *AIQualityHandler) ScoreRecent(c echo.Context) error {
	var req qualityRecentRequest
	if err := c.Bind(&req); err != nil {
		// body 可缺省，忽略绑定错误
		req.Limit = 0
	}
	limit := req.Limit
	if limit <= 0 {
		limit = qualityRecentDflt
	}
	if limit > qualityRecentLimit {
		limit = qualityRecentLimit
	}

	entries, err := h.entryRepo.List(c.Request().Context(), repository.EntryListFilter{
		Limit:                limit,
		ContentTruncate:      0,
		OnlyQualityAutoScore: true,
	})
	if err != nil {
		logger.Warn("ai quality recent list failed", "module", "handler", "action", "list", "resource", "ai_quality", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}

	items := make(map[string]qualityItem, len(entries))
	for _, entry := range entries {
		key := strconv.FormatInt(entry.ID, 10)
		items[key] = h.scoreOne(c, entry)
	}
	return c.JSON(http.StatusOK, qualityItemsResponse{Items: items})
}

// GetLabels 只读地取已落库的质量打分标签（不触发生成）。
// @Summary Get cached AI quality labels
// @Description Return cached AI quality labels for the given entries without triggering scoring.
// @Tags ai
// @Produce json
// @Param entryIds query string true "Comma-separated entry IDs"
// @Success 200 {object} qualityItemsResponse
// @Failure 400 {object} errorResponse
// @Router /ai/quality/labels [get]
func (h *AIQualityHandler) GetLabels(c echo.Context) error {
	raw := strings.TrimSpace(c.QueryParam("entryIds"))
	if raw == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "entryIds is required"})
	}
	ids := make([]int64, 0, 16)
	for _, part := range strings.Split(raw, ",") {
		id, err := strconv.ParseInt(strings.TrimSpace(part), 10, 64)
		if err != nil || id <= 0 {
			continue
		}
		ids = append(ids, id)
	}
	if len(ids) == 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entryIds"})
	}

	cached, err := h.qualityRepo.GetBatch(c.Request().Context(), ids)
	if err != nil {
		logger.Warn("ai quality labels get failed", "module", "handler", "action", "list", "resource", "ai_quality", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}
	items := make(map[string]qualityItem, len(cached))
	for entryID, q := range cached {
		items[strconv.FormatInt(entryID, 10)] = qualityItem{
			Quality:       q.Quality,
			Category:      q.Category,
			IsAd:          q.IsAd,
			AdProb:        q.AdProb,
			IsClickbait:   q.IsClickbait,
			ClickbaitProb: q.ClickbaitProb,
			Confidence:    q.Confidence,
			Model:         q.Model,
			ProviderName:  q.ProviderName,
			Details:       parseQualityDetails(q.Details),
		}
	}
	return c.JSON(http.StatusOK, qualityItemsResponse{Items: items})
}

// scoreOne 对单条条目打分并落库；失败时返回带 error 的项，不中断整单。
// 算分 + 落库复用 service.ScoreEntryToRepo，与入库自动打分共用同一份实现。
func (h *AIQualityHandler) scoreOne(c echo.Context, entry model.Entry) qualityItem {
	title := ""
	if entry.Title != nil {
		title = *entry.Title
	}
	item := qualityItem{Title: title}
	score, err := service.ScoreEntryToRepo(c.Request().Context(), h.service, h.qualityRepo, entry)
	if err != nil {
		logger.Warn("ai quality score failed", "module", "handler", "action", "score", "resource", "ai_quality", "result", "failed", "entry_id", entry.ID, "error", err)
		item.Error = err.Error()
		return item
	}
	item.Quality = score.Quality
	item.Category = score.Category
	item.IsAd = score.IsAd
	item.AdProb = score.AdProb
	item.IsClickbait = score.IsClickbait
	item.ClickbaitProb = score.ClickbaitProb
	item.Confidence = score.Confidence
	item.Model = score.Model
	item.ProviderName = score.ProviderName
	item.Details = pickQualityDetails(score.Details)
	return item
}

// GetHistory 设置页「质量打分预览」的初始数据：按最近一次打分时间倒序列出已落库的打分记录（不触发打分）。
// @Summary List recently scored entries
// @Description Return entries that already have a persisted AI quality score, newest scoring first, with title, feed name and scoring time. Read-only: never triggers scoring.
// @Tags ai
// @Produce json
// @Param limit query int false "Max entries (default 20, max 50)"
// @Success 200 {object} qualityHistoryResponse
// @Router /ai/quality/history [get]
func (h *AIQualityHandler) GetHistory(c echo.Context) error {
	limit := qualityHistoryDflt
	if raw := strings.TrimSpace(c.QueryParam("limit")); raw != "" {
		parsed, err := strconv.Atoi(raw)
		if err != nil || parsed <= 0 {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid limit"})
		}
		limit = min(parsed, qualityRecentLimit)
	}

	records, err := h.qualityRepo.ListRecent(c.Request().Context(), limit)
	if err != nil {
		logger.Warn("ai quality history list failed", "module", "handler", "action", "list", "resource", "ai_quality", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}

	scored := make([]qualityHistoryEntry, 0, len(records))
	for _, record := range records {
		q := record.Quality
		scoredAt := q.UpdatedAt
		entry := qualityHistoryEntry{
			EntryID: strconv.FormatInt(q.EntryID, 10),
			Entry: qualityItem{
				Title:         record.Title,
				Quality:       q.Quality,
				Category:      q.Category,
				IsAd:          q.IsAd,
				AdProb:        q.AdProb,
				IsClickbait:   q.IsClickbait,
				ClickbaitProb: q.ClickbaitProb,
				Confidence:    q.Confidence,
				Model:         q.Model,
				ProviderName:  q.ProviderName,
				Details:       parseQualityDetails(q.Details),
			},
			Feed: record.Feed,
		}
		if record.FeedID > 0 {
			entry.FeedID = strconv.FormatInt(record.FeedID, 10)
		}
		if !scoredAt.IsZero() {
			entry.ScoredAt = &scoredAt
		}
		scored = append(scored, entry)
	}
	// 仓储已按 updated_at 倒序；这里再按时间显式排序一次，保证接口契约不依赖 SQL 细节。
	sort.SliceStable(scored, func(i, j int) bool {
		left, right := scored[i].ScoredAt, scored[j].ScoredAt
		if left == nil || right == nil {
			return left != nil
		}
		return left.After(*right)
	})
	return c.JSON(http.StatusOK, qualityHistoryResponse{Scored: scored})
}
