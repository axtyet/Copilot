package handler

import (
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/labstack/echo/v4"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

// FilterHandler 过滤规则（自动化）的 HTTP 层。
// 规则 = 作用域（全部/分类/订阅）+ 条件 + 动作；执行点在抓取入库之后，只改自己库里的标记。
type FilterHandler struct {
	service service.FilterService
}

func NewFilterHandler(service service.FilterService) *FilterHandler {
	return &FilterHandler{service: service}
}

func (h *FilterHandler) RegisterRoutes(g *echo.Group) {
	g.GET("/filters", h.List)
	g.POST("/filters", h.Create)
	// 注意：/filters/parse 与 /filters/exception 是固定段，必须排在 /filters/:id 之前
	g.POST("/filters/parse", h.ParseNaturalLanguage)
	g.POST("/filters/exception", h.CreateException)
	g.PATCH("/filters/:id", h.Update)
	g.DELETE("/filters/:id", h.Delete)
	g.POST("/filters/preview", h.Preview)
	// 清空 AI 条件判定缓存（entry_ai_judgements）。挂在 /api 鉴权组下，需登录；
	// 范围仅 AI 条件判定缓存（intent / ai_relevance），不含阅读判定缓存 entry_ai_decision。
	g.POST("/ai/judgements/clear", h.ClearAIJudgements)
	g.POST("/filters/:id/apply", h.ApplyToHistory)
	g.POST("/filters/:id/revert", h.Revert)
	g.GET("/filters/:id/impact", h.RevertImpact)
	g.GET("/filters/:id/matches", h.ListMatches)
	g.GET("/filters/view-counts", h.ViewCounts)
}

type filterConditionRequest struct {
	Logic    string `json:"logic,omitempty"`
	Negate   bool   `json:"negate"`
	Field    string `json:"field"`
	Operator string `json:"operator"`
	Value    string `json:"value"`
}

type filterActionsPayload struct {
	Mute       bool `json:"mute"`
	Unmute     bool `json:"unmute"`
	Fold       bool `json:"fold"`
	MarkRead   bool `json:"markRead"`
	MarkUnread bool `json:"markUnread"`
	Star       bool `json:"star"`
	Unstar     bool `json:"unstar"`
	KeepOnly   bool `json:"keepOnly"`
	// P2 动作：条目级「打开时自动翻译 / 自动摘要」标记 + 出网 webhook
	Translate  bool   `json:"translate"`
	Summarize  bool   `json:"summarize"`
	Webhook    bool   `json:"webhook"`
	WebhookURL string `json:"webhookUrl,omitempty"`
	// PluginActions 插件贡献的动作（55 批；bark 的「推送到手机」等）。
	// 必须在这层出/入都带上，否则编辑器改一条规则再保存会把推送动作悄悄丢掉。
	PluginActions []model.PluginActionRef `json:"pluginActions,omitempty"`
}

type filterWriteRequest struct {
	Name      string   `json:"name"`
	Enabled   *bool    `json:"enabled"`
	Position  *int     `json:"position"`
	Kind      string   `json:"kind"`
	ScopeType string   `json:"scopeType"`
	ScopeID   *string  `json:"scopeId"`
	ScopeIDs  []string `json:"scopeIds"`
	// EntryIDs 预览专用：非空时只评测所选条目（最多 50 条，见 service.previewSelectedMaxEntries）。
	EntryIDs []string `json:"entryIds,omitempty"`
	// 视图专用（用户 11-5）：只在哪些内容类型下显示 / 自定义图标
	ContentTypes []string                 `json:"contentTypes"`
	Icon         string                   `json:"icon"`
	Conditions   []filterConditionRequest `json:"conditions"`
	Actions      filterActionsPayload     `json:"actions"`
}

type filterResponse struct {
	ID            string                   `json:"id"`
	Name          string                   `json:"name"`
	Enabled       bool                     `json:"enabled"`
	Position      int                      `json:"position"`
	Kind          string                   `json:"kind"`
	ScopeType     string                   `json:"scopeType"`
	ScopeID       *string                  `json:"scopeId,omitempty"`
	ScopeIDs      []string                 `json:"scopeIds,omitempty"`
	ContentTypes  []string                 `json:"contentTypes,omitempty"`
	Icon          string                   `json:"icon,omitempty"`
	Conditions    []filterConditionRequest `json:"conditions"`
	Actions       filterActionsPayload     `json:"actions"`
	MatchCount    int64                    `json:"matchCount"`
	LastMatchedAt *string                  `json:"lastMatchedAt,omitempty"`
	// LastError / LastErrorAt：这条规则最近一次执行失败的原因（webhook 投递失败、AI 判定失败）
	LastError   *string `json:"lastError,omitempty"`
	LastErrorAt *string `json:"lastErrorAt,omitempty"`
	CreatedAt   string  `json:"createdAt"`
	UpdatedAt   string  `json:"updatedAt"`
}

type filterListResponse struct {
	Filters []filterResponse `json:"filters"`
}

type filterPreviewItem struct {
	ID                string                  `json:"id"`
	Title             string                  `json:"title"`
	FeedTitle         string                  `json:"feedTitle"`
	PublishedAt       *string                 `json:"publishedAt,omitempty"`
	Actions           filterActionsPayload    `json:"actions"`
	MatchedConditions []model.FilterCondition `json:"matchedConditions,omitempty"`
	Matched           bool                    `json:"matched"`
	InScope           bool                    `json:"inScope"`
}

type filterPreviewResponse struct {
	Scanned       int `json:"scanned"`
	MatchedCount  int `json:"matchedCount"`
	MuteCount     int `json:"muteCount"`
	FoldCount     int `json:"foldCount"`
	MarkReadCount int `json:"markReadCount"`
	StarCount     int `json:"starCount"`
	// AI 条件的预览口径：预览会真发起 Jev 判定（一次最多新判 40 条样本），
	// 判成的进缓存、再点秒出；返回样本总数 / 判成（新判 + 缓存）/ 未判及原因。
	AISampleTotal int                 `json:"aiSampleTotal"`
	AIJudged      int                 `json:"aiJudged"`
	AINew         int                 `json:"aiNew"`
	AICached      int                 `json:"aiCached"`
	AIUnjudged    int                 `json:"aiUnjudged"`
	AISkipReasons []string            `json:"aiSkipReasons,omitempty"`
	Matched       []filterPreviewItem `json:"matched"`
	Results       []filterPreviewItem `json:"results,omitempty"`
}

type filterRevertResponse struct {
	Reverted int64 `json:"reverted"`
}

// aiJudgementsClearResponse 清空 AI 条件判定缓存的返回：deleted = 本次删掉的 entry_ai_judgements 行数。
type aiJudgementsClearResponse struct {
	Deleted int64 `json:"deleted"`
}

// filterRevertRequest 撤销的勾选（用户 11-23：可以只撤其中几条）。
// entryIds 留空 = 全部（保持老行为）；includeStarred = 连规则加过的星一起撤。
type filterRevertRequest struct {
	EntryIDs       []string `json:"entryIds"`
	IncludeStarred bool     `json:"includeStarred"`
}

// filterImpactItem 撤销影响清单里的一行（前端列表用）。
type filterImpactItem struct {
	EntryID     string               `json:"entryId"`
	Title       string               `json:"title"`
	FeedTitle   string               `json:"feedTitle"`
	PublishedAt string               `json:"publishedAt"`
	Read        bool                 `json:"read"`
	Starred     bool                 `json:"starred"`
	Muted       bool                 `json:"muted"`
	Folded      bool                 `json:"folded"`
	Actions     filterActionsPayload `json:"actions"`
}

type filterImpactResponse struct {
	Items []filterImpactItem `json:"items"`
	Total int                `json:"total"`
}

type filterApplyHistoryResponse struct {
	Scanned int `json:"scanned"`
	Applied int `json:"applied"`
}

type filterMatchItem struct {
	ID         string               `json:"id"`
	FilterID   string               `json:"filterId"`
	EntryID    string               `json:"entryId"`
	EntryTitle string               `json:"entryTitle"`
	FeedTitle  string               `json:"feedTitle"`
	Actions    filterActionsPayload `json:"actions"`
	CreatedAt  string               `json:"createdAt"`
}

type filterMatchesResponse struct {
	Matches []filterMatchItem `json:"matches"`
}

type filterDraftRequest struct {
	// Text 用户说的一句人话（「把标题里带赞助的广告都静音」）
	Text string `json:"text"`
}

// filterDraftResponse 自然语言建规则的结果：一份可直接填进编辑器抽屉的草稿（尚未落库）。
type filterDraftResponse struct {
	Name       string                   `json:"name"`
	ScopeType  string                   `json:"scopeType"`
	ScopeID    *string                  `json:"scopeId,omitempty"`
	Conditions []filterConditionRequest `json:"conditions"`
	Actions    filterActionsPayload     `json:"actions"`
	// Notes：模型给出的一句话解释；Warnings：被修正/丢弃的东西（必须显示给用户）
	Notes    string   `json:"notes,omitempty"`
	Warnings []string `json:"warnings,omitempty"`
}

type filterExceptionRequest struct {
	EntryID string `json:"entryId"`
}

// List returns all filter rules ordered by position.
// @Summary List filter rules
// @Description Get all automation rules ordered by match position (first match wins)
// @Tags filters
// @Produce json
// @Success 200 {object} filterListResponse
// @Router /filters [get]
func (h *FilterHandler) List(c echo.Context) error {
	filters, err := h.service.List(c.Request().Context())
	if err != nil {
		logger.Error("filter list failed", "module", "handler", "action", "list", "resource", "filter", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}

	response := filterListResponse{Filters: make([]filterResponse, len(filters))}
	for i, filter := range filters {
		response.Filters[i] = toFilterResponse(filter)
	}
	return c.JSON(http.StatusOK, response)
}

// Create creates a filter rule.
// @Summary Create filter rule
// @Description Create an automation rule (scope + conditions + actions)
// @Tags filters
// @Accept json
// @Produce json
// @Param request body filterWriteRequest true "Filter rule"
// @Success 201 {object} filterResponse
// @Failure 400 {object} errorResponse
// @Router /filters [post]
func (h *FilterHandler) Create(c echo.Context) error {
	params, err := bindFilterWriteRequest(c)
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
	}

	created, err := h.service.Create(c.Request().Context(), params)
	if err != nil {
		return writeFilterError(c, err)
	}

	logger.Info("filter created", "module", "handler", "action", "create", "resource", "filter", "result", "ok", "filter_id", created.ID)
	return c.JSON(http.StatusCreated, toFilterResponse(created))
}

// Update updates a filter rule.
// @Summary Update filter rule
// @Description Update name, scope, conditions, actions, enabled flag or match position
// @Tags filters
// @Accept json
// @Produce json
// @Param id path int true "Filter ID"
// @Param request body filterWriteRequest true "Filter rule"
// @Success 200 {object} filterResponse
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /filters/{id} [patch]
func (h *FilterHandler) Update(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	params, err := bindFilterWriteRequest(c)
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
	}

	updated, err := h.service.Update(c.Request().Context(), id, params)
	if err != nil {
		return writeFilterError(c, err)
	}

	logger.Info("filter updated", "module", "handler", "action", "update", "resource", "filter", "result", "ok", "filter_id", id)
	return c.JSON(http.StatusOK, toFilterResponse(updated))
}

// Delete deletes a filter rule.
// @Summary Delete filter rule
// @Description Delete a rule; pass revert=true to also restore the entries it muted
// @Tags filters
// @Produce json
// @Param id path int true "Filter ID"
// @Param revert query bool false "Restore entries muted by this rule"
// @Success 200 {object} filterRevertResponse
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /filters/{id} [delete]
func (h *FilterHandler) Delete(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}

	reverted, err := h.service.Delete(c.Request().Context(), id, c.QueryParam("revert") == "true")
	if err != nil {
		return writeFilterError(c, err)
	}

	logger.Info("filter deleted", "module", "handler", "action", "delete", "resource", "filter", "result", "ok", "filter_id", id, "reverted", reverted)
	return c.JSON(http.StatusOK, filterRevertResponse{Reverted: reverted})
}

// ViewCounts 数每条保存视图当前命中的条目数（侧栏「收藏 / 视图」的数量角标）。
// @Summary Count entries matched by each saved view
// @Tags filters
// @Produce json
// @Param contentType query string false "Only count this content type (article|picture|video|notification|social|podcast|allview); allview = no content-type filter (all content types)"
// @Success 200 {object} viewCountsResponse
// @Failure 400 {object} errorResponse
// @Failure 500 {object} errorResponse
// @Router /filters/view-counts [get]
func (h *FilterHandler) ViewCounts(c echo.Context) error {
	// allview（前端新增一级「全部视图」）等同不按内容类型过滤：传 nil 给 CountViewMatches，
	// 绝不把字面量 allview 交给 SQL 当 feed type 过滤；非法值仍 400。
	contentType, ok := parseContentTypeFilter(c.QueryParam("contentType"))
	if !ok {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid contentType"})
	}
	counts, err := h.service.CountViewMatches(c.Request().Context(), contentType)
	if err != nil {
		return writeServiceError(c, err)
	}
	payload := make(map[string]int, len(counts))
	for id, count := range counts {
		payload[strconv.FormatInt(id, 10)] = count
	}
	return c.JSON(http.StatusOK, viewCountsResponse{Counts: payload})
}

// viewCountsResponse 视图 id（字符串化，对齐其它计数接口）→ 命中条目数。
type viewCountsResponse struct {
	Counts map[string]int `json:"counts"`
}

// Preview dry-runs a rule body without writing anything.
// @Summary Preview filter rule
// @Description Dry-run a rule against the most recent entries in its scope (no writes)
// @Tags filters
// @Accept json
// @Produce json
// @Param limit query int false "How many recent entries to scan (default 200)"
// @Param request body filterWriteRequest true "Filter rule"
// @Success 200 {object} filterPreviewResponse
// @Failure 400 {object} errorResponse
// @Router /filters/preview [post]
func (h *FilterHandler) Preview(c echo.Context) error {
	params, err := bindFilterWriteRequest(c)
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
	}

	limit := 200
	if raw := c.QueryParam("limit"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed > 0 {
			limit = parsed
		}
	}

	result, err := h.service.Preview(c.Request().Context(), params, limit)
	if err != nil {
		return writeFilterError(c, err)
	}

	response := filterPreviewResponse{
		Scanned:       result.Scanned,
		MatchedCount:  result.MatchedCount,
		MuteCount:     result.MuteCount,
		FoldCount:     result.FoldCount,
		MarkReadCount: result.MarkReadCount,
		StarCount:     result.StarCount,
		AISampleTotal: result.AISampleTotal,
		AIJudged:      result.AIJudged,
		AINew:         result.AINew,
		AICached:      result.AICached,
		AIUnjudged:    result.AIUnjudged,
		AISkipReasons: result.AISkipReasons,
		Matched:       make([]filterPreviewItem, len(result.Matched)),
	}
	for i, item := range result.Matched {
		response.Matched[i] = toFilterPreviewItem(item)
	}
	if result.Results != nil {
		response.Results = make([]filterPreviewItem, len(result.Results))
		for i, item := range result.Results {
			response.Results[i] = toFilterPreviewItem(item)
		}
	}
	return c.JSON(http.StatusOK, response)
}

// ClearAIJudgements 清空 AI 条件判定缓存（预览页「清除判定缓存」按钮）。
//
// 权限：挂在 /api 鉴权组下，需登录（单用户实例即管理员，无额外角色）。
// 范围：只清 entry_ai_judgements（AI 条件 intent / ai_relevance 的判定缓存），返回删除行数；
// 不碰阅读判定缓存 entry_ai_decision、不碰 filter_matches / entries / filters。
// 清完后同一规则下次预览会重新调用模型判定（aiNew 全量、aiCached 归零）。
//
// @Summary Clear AI condition judgement cache
// @Description Delete all cached AI condition judgements (intent / ai_relevance). Does not touch reading decision cache (entry_ai_decision).
// @Tags filters
// @Produce json
// @Success 200 {object} aiJudgementsClearResponse
// @Router /ai/judgements/clear [post]
func (h *FilterHandler) ClearAIJudgements(c echo.Context) error {
	deleted, err := h.service.ClearAIJudgements(c.Request().Context())
	if err != nil {
		return writeFilterError(c, err)
	}
	logger.Info("ai judgement cache cleared", "module", "handler", "action", "clear", "resource", "entry_ai_judgements", "result", "ok", "deleted", deleted)
	return c.JSON(http.StatusOK, aiJudgementsClearResponse{Deleted: deleted})
}

func toFilterPreviewItem(item service.FilterPreviewItem) filterPreviewItem {
	out := filterPreviewItem{
		ID:                idToString(item.ID),
		Title:             item.Title,
		FeedTitle:         item.FeedTitle,
		Actions:           toActionsPayload(item.Actions),
		MatchedConditions: item.MatchedConditions,
		Matched:           item.Matched,
		InScope:           item.InScope,
	}
	if item.PublishedAt != nil {
		formatted := item.PublishedAt.UTC().Format(time.RFC3339)
		out.PublishedAt = &formatted
	}
	return out
}

// ApplyToHistory re-runs the rule chain over historical entries in the rule's scope.
// @Summary Apply rule to history
// @Description Backfill: run the rule chain (first match wins, idempotent) over the most recent entries in this rule's scope
// @Tags filters
// @Produce json
// @Param id path int true "Filter ID"
// @Param limit query int false "How many recent entries to scan (default 500, max 2000)"
// @Success 200 {object} filterApplyHistoryResponse
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /filters/{id}/apply [post]
func (h *FilterHandler) ApplyToHistory(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}

	limit := 500
	if raw := c.QueryParam("limit"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed > 0 {
			limit = parsed
		}
	}

	scanned, applied, err := h.service.ApplyToHistory(c.Request().Context(), id, limit)
	if err != nil {
		return writeFilterError(c, err)
	}

	logger.Info("filter applied to history", "module", "handler", "action", "apply", "resource", "filter", "result", "ok", "filter_id", id, "scanned", scanned, "applied", applied)
	return c.JSON(http.StatusOK, filterApplyHistoryResponse{Scanned: scanned, Applied: applied})
}

// Revert restores the entries muted by a rule.
// @Summary Revert filter rule
// @Description Clear the marks written by this rule (muted off, muted entries back to unread)
// @Tags filters
// @Produce json
// @Param id path int true "Filter ID"
// @Success 200 {object} filterRevertResponse
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /filters/{id}/revert [post]
func (h *FilterHandler) Revert(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}

	// 请求体可选：不传 = 全部撤销（老行为）；传了 entryIds 就只撤这几条。
	var req filterRevertRequest
	_ = c.Bind(&req)
	entryIDs := make([]int64, 0, len(req.EntryIDs))
	for _, raw := range req.EntryIDs {
		parsed, parseErr := strconv.ParseInt(raw, 10, 64)
		if parseErr != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entryIds"})
		}
		entryIDs = append(entryIDs, parsed)
	}

	reverted, err := h.service.RevertSelected(c.Request().Context(), id, entryIDs, req.IncludeStarred)
	if err != nil {
		return writeFilterError(c, err)
	}

	logger.Info("filter reverted", "module", "handler", "action", "revert", "resource", "filter", "result", "ok", "filter_id", id, "reverted", reverted, "selected", len(entryIDs), "include_starred", req.IncludeStarred)
	return c.JSON(http.StatusOK, filterRevertResponse{Reverted: reverted})
}

// RevertImpact 撤销前的影响清单（用户 11-23：先看会动哪些条目，再勾选要撤的）。
// @Summary List revert impact
// @Description List the entries this rule still owns (what a revert would change)
// @Tags filters
// @Produce json
// @Param id path int true "Filter ID"
// @Param limit query int false "Max records (default 5000)"
// @Success 200 {object} filterImpactResponse
// @Failure 400 {object} errorResponse
// @Router /filters/{id}/impact [get]
func (h *FilterHandler) RevertImpact(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}

	limit := 5000
	if raw := c.QueryParam("limit"); raw != "" {
		if parsed, parseErr := strconv.Atoi(raw); parseErr == nil && parsed > 0 {
			limit = parsed
		}
	}

	items, err := h.service.RevertImpact(c.Request().Context(), id, limit)
	if err != nil {
		return writeFilterError(c, err)
	}

	response := filterImpactResponse{Items: make([]filterImpactItem, len(items)), Total: len(items)}
	for i, item := range items {
		response.Items[i] = filterImpactItem{
			EntryID:     idToString(item.EntryID),
			Title:       item.Title,
			FeedTitle:   item.FeedTitle,
			PublishedAt: item.PublishedAt,
			Read:        item.Read,
			Starred:     item.Starred,
			Muted:       item.Muted,
			Folded:      item.Folded,
			Actions: filterActionsPayload{
				Mute:          item.Actions.Mute,
				Unmute:        item.Actions.Unmute,
				Fold:          item.Actions.Fold,
				MarkRead:      item.Actions.MarkRead,
				MarkUnread:    item.Actions.MarkUnread,
				Star:          item.Actions.Star,
				Unstar:        item.Actions.Unstar,
				KeepOnly:      item.Actions.KeepOnly,
				Translate:     item.Actions.Translate,
				Summarize:     item.Actions.Summarize,
				Webhook:       item.Actions.Webhook,
				PluginActions: item.Actions.PluginActions,
			},
		}
	}
	return c.JSON(http.StatusOK, response)
}

// ListMatches returns the recent match log of a rule.
// @Summary List filter matches
// @Description Get the recent entries this rule matched (audit log for "why is this hidden")
// @Tags filters
// @Produce json
// @Param id path int true "Filter ID"
// @Param limit query int false "Max records (default 50)"
// @Success 200 {object} filterMatchesResponse
// @Failure 400 {object} errorResponse
// @Router /filters/{id}/matches [get]
func (h *FilterHandler) ListMatches(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}

	limit := 50
	if raw := c.QueryParam("limit"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed > 0 {
			limit = parsed
		}
	}

	matches, err := h.service.ListMatches(c.Request().Context(), id, limit)
	if err != nil {
		return writeFilterError(c, err)
	}

	response := filterMatchesResponse{Matches: make([]filterMatchItem, len(matches))}
	for i, match := range matches {
		response.Matches[i] = filterMatchItem{
			ID:         idToString(match.ID),
			FilterID:   idToString(match.FilterID),
			EntryID:    idToString(match.EntryID),
			EntryTitle: match.EntryTitle,
			FeedTitle:  match.FeedTitle,
			Actions:    toActionsPayload(match.Actions),
			CreatedAt:  match.CreatedAt.UTC().Format(time.RFC3339),
		}
	}
	return c.JSON(http.StatusOK, response)
}

// ParseNaturalLanguage turns a plain-language request into a rule draft (nothing is saved).
// @Summary Parse natural-language rule
// @Description Ask the configured AI provider to turn a sentence into a rule draft; the client confirms it in the editor
// @Tags filters
// @Accept json
// @Produce json
// @Param request body filterDraftRequest true "Natural language request"
// @Success 200 {object} filterDraftResponse
// @Failure 400 {object} errorResponse
// @Failure 422 {object} errorResponse
// @Router /filters/parse [post]
func (h *FilterHandler) ParseNaturalLanguage(c echo.Context) error {
	var req filterDraftRequest
	if err := c.Bind(&req); err != nil || strings.TrimSpace(req.Text) == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}

	draft, err := h.service.ParseNaturalLanguage(c.Request().Context(), req.Text)
	if err != nil {
		return writeFilterError(c, err)
	}

	response := filterDraftResponse{
		Name:      draft.Name,
		ScopeType: draft.ScopeType,
		Actions:   toActionsPayload(draft.Actions),
		Notes:     draft.Notes,
		Warnings:  draft.Warnings,
	}
	if draft.ScopeID != nil {
		response.ScopeID = idPtrToString(draft.ScopeID)
	}
	response.Conditions = make([]filterConditionRequest, len(draft.Conditions))
	for i, condition := range draft.Conditions {
		response.Conditions[i] = filterConditionRequest{
			Logic:    condition.Logic,
			Negate:   condition.Negate,
			Field:    condition.Field,
			Operator: condition.Operator,
			Value:    condition.Value,
		}
	}

	logger.Info("filter draft parsed", "module", "handler", "action", "parse", "resource", "filter", "result", "ok")
	return c.JSON(http.StatusOK, response)
}

// CreateException turns "this entry was caught by mistake" into an exception rule.
// @Summary Create exception rule for an entry
// @Description Create a front-of-chain rule that only reverts actions (unmute + unread) for this entry's link, and release that entry now
// @Tags filters
// @Accept json
// @Produce json
// @Param request body filterExceptionRequest true "Entry to exempt"
// @Success 201 {object} filterResponse
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /filters/exception [post]
func (h *FilterHandler) CreateException(c echo.Context) error {
	var req filterExceptionRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	entryID, err := strconv.ParseInt(strings.TrimSpace(req.EntryID), 10, 64)
	if err != nil || entryID <= 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entryId"})
	}

	created, err := h.service.CreateException(c.Request().Context(), entryID)
	if err != nil {
		return writeFilterError(c, err)
	}

	logger.Info("filter exception created", "module", "handler", "action", "create", "resource", "filter", "result", "ok", "filter_id", created.ID, "entry_id", entryID)
	return c.JSON(http.StatusCreated, toFilterResponse(created))
}

// bindFilterWriteRequest 把请求体翻成 service 入参（scopeId 是 snowflake 字符串）。
func bindFilterWriteRequest(c echo.Context) (service.FilterWriteParams, error) {
	var req filterWriteRequest
	if err := c.Bind(&req); err != nil {
		return service.FilterWriteParams{}, errors.New("invalid request")
	}

	params := service.FilterWriteParams{
		Name:      req.Name,
		Enabled:   req.Enabled,
		Position:  req.Position,
		Kind:      req.Kind,
		ScopeType: req.ScopeType,
		Actions:   toFilterActions(req.Actions),
	}

	if req.ScopeID != nil && *req.ScopeID != "" {
		if req.ScopeType == model.FilterScopeView {
			// 范围=视图时 scopeId 是内容类型视图 key（article / picture / ... / plugin:<plugin>:<id>）
			params.ScopeView = strings.TrimSpace(*req.ScopeID)
		} else {
			scopeID, err := strconv.ParseInt(*req.ScopeID, 10, 64)
			if err != nil || scopeID <= 0 {
				return service.FilterWriteParams{}, errors.New("invalid scopeId")
			}
			params.ScopeID = &scopeID
		}
	}
	params.ContentTypes = req.ContentTypes
	params.Icon = req.Icon

	// 多选订阅（用户 11-16）：同样是 snowflake 字符串
	for _, raw := range req.ScopeIDs {
		if raw == "" {
			continue
		}
		scopeID, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || scopeID <= 0 {
			return service.FilterWriteParams{}, errors.New("invalid scopeIds")
		}
		params.ScopeIDs = append(params.ScopeIDs, scopeID)
	}

	// 预览手动选条目：snowflake 字符串 → int64，保留顺序、去重，最多 50 条。
	seenEntryIDs := make(map[int64]struct{}, len(req.EntryIDs))
	for _, raw := range req.EntryIDs {
		raw = strings.TrimSpace(raw)
		if raw == "" {
			continue
		}
		entryID, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || entryID <= 0 {
			return service.FilterWriteParams{}, errors.New("invalid entryIds")
		}
		if _, dup := seenEntryIDs[entryID]; dup {
			continue
		}
		seenEntryIDs[entryID] = struct{}{}
		params.EntryIDs = append(params.EntryIDs, entryID)
		if len(params.EntryIDs) > 50 {
			return service.FilterWriteParams{}, errors.New("at most 50 entryIds")
		}
	}

	conditions := make([]model.FilterCondition, len(req.Conditions))
	for i, condition := range req.Conditions {
		conditions[i] = model.FilterCondition{
			Logic:    condition.Logic,
			Negate:   condition.Negate,
			Field:    condition.Field,
			Operator: condition.Operator,
			Value:    condition.Value,
		}
	}
	params.Conditions = conditions

	return params, nil
}

// writeFilterError 把规则相关的业务错误映射成 400/404/422（其余走通用映射）。
func writeFilterError(c echo.Context, err error) error {
	switch {
	case errors.Is(err, service.ErrFilterNotFound), errors.Is(err, service.ErrEntryNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: "not found"})
	case errors.Is(err, service.ErrAIUnavailable):
		// 前端据此提示「先去 设置 → AI 配好 provider / API key / model」
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "ai_not_configured"})
	case errors.Is(err, service.ErrAIDraftInvalid):
		return c.JSON(http.StatusUnprocessableEntity, errorResponse{Error: "ai_draft_invalid"})
	case errors.Is(err, service.ErrInvalidFilter):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid filter"})
	default:
		return writeServiceError(c, err)
	}
}

func toFilterResponse(filter model.Filter) filterResponse {
	kind := filter.Kind
	if kind == "" {
		kind = model.FilterKindRule
	}
	scopeID := idPtrToString(filter.ScopeID)
	if filter.ScopeView != "" {
		// 范围=内容类型视图时，scopeId 直接返回内容类型视图 key（前端统一读 scopeId）。
		value := filter.ScopeView
		scopeID = &value
	}
	response := filterResponse{
		ID:         idToString(filter.ID),
		Name:       filter.Name,
		Enabled:    filter.Enabled,
		Position:   filter.Position,
		Kind:       kind,
		ScopeType:  filter.ScopeType,
		ScopeID:    scopeID,
		Actions:    toActionsPayload(filter.Actions),
		MatchCount: filter.MatchCount,
		CreatedAt:  filter.CreatedAt.UTC().Format(time.RFC3339),
		UpdatedAt:  filter.UpdatedAt.UTC().Format(time.RFC3339),
	}
	// 多选订阅：id 一律以字符串出（snowflake 超出 JS 安全整数范围）
	if len(filter.ScopeIDs) > 0 {
		response.ScopeIDs = make([]string, 0, len(filter.ScopeIDs))
		for _, id := range filter.ScopeIDs {
			response.ScopeIDs = append(response.ScopeIDs, idToString(id))
		}
	}
	response.ContentTypes = filter.ContentTypes
	response.Icon = filter.Icon
	response.Conditions = make([]filterConditionRequest, len(filter.Conditions))
	for i, condition := range filter.Conditions {
		response.Conditions[i] = filterConditionRequest{
			Logic:    condition.Logic,
			Negate:   condition.Negate,
			Field:    condition.Field,
			Operator: condition.Operator,
			Value:    condition.Value,
		}
	}
	if filter.LastMatchedAt != nil {
		formatted := filter.LastMatchedAt.UTC().Format(time.RFC3339)
		response.LastMatchedAt = &formatted
	}
	if filter.LastError != nil && *filter.LastError != "" {
		message := *filter.LastError
		response.LastError = &message
	}
	if filter.LastErrorAt != nil {
		formatted := filter.LastErrorAt.UTC().Format(time.RFC3339)
		response.LastErrorAt = &formatted
	}
	return response
}

func toActionsPayload(actions model.FilterActions) filterActionsPayload {
	return filterActionsPayload{
		Mute:          actions.Mute,
		Unmute:        actions.Unmute,
		Fold:          actions.Fold,
		MarkRead:      actions.MarkRead,
		MarkUnread:    actions.MarkUnread,
		Star:          actions.Star,
		Unstar:        actions.Unstar,
		KeepOnly:      actions.KeepOnly,
		Translate:     actions.Translate,
		Summarize:     actions.Summarize,
		Webhook:       actions.Webhook,
		WebhookURL:    actions.WebhookURL,
		PluginActions: actions.PluginActions,
	}
}

func toFilterActions(payload filterActionsPayload) model.FilterActions {
	return model.FilterActions{
		Mute:          payload.Mute,
		Unmute:        payload.Unmute,
		Fold:          payload.Fold,
		MarkRead:      payload.MarkRead,
		MarkUnread:    payload.MarkUnread,
		Star:          payload.Star,
		Unstar:        payload.Unstar,
		KeepOnly:      payload.KeepOnly,
		Translate:     payload.Translate,
		Summarize:     payload.Summarize,
		Webhook:       payload.Webhook,
		WebhookURL:    strings.TrimSpace(payload.WebhookURL),
		PluginActions: sanitizePluginActions(payload.PluginActions),
	}
}

// sanitizePluginActions 插件动作入参整理：插件/动作 id 去空格，配置值去两端空格（空 map 归一成 nil）。
func sanitizePluginActions(refs []model.PluginActionRef) []model.PluginActionRef {
	if len(refs) == 0 {
		return nil
	}
	out := make([]model.PluginActionRef, 0, len(refs))
	for _, ref := range refs {
		pluginID := strings.TrimSpace(ref.Plugin)
		actionID := strings.TrimSpace(ref.Action)
		if pluginID == "" || actionID == "" {
			continue
		}
		config := make(map[string]string, len(ref.Config))
		for key, value := range ref.Config {
			config[key] = strings.TrimSpace(value)
		}
		if len(config) == 0 {
			config = nil
		}
		out = append(out, model.PluginActionRef{Plugin: pluginID, Action: actionID, Config: config})
	}
	if len(out) == 0 {
		return nil
	}
	return out
}
