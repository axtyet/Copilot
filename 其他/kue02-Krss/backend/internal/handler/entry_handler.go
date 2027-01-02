package handler

import (
	"context"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/labstack/echo/v4"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

const maxEntryReadBatchIDs = 1000

type EntryHandler struct {
	service            service.EntryService
	readabilityService service.ReadabilityService
	qualityScorer      service.QualityAutoScorer
	recommend          service.RecommendService
	// profileLearner 自动画像归纳器：进入推荐视图且无画像时后台触发一次；可空。
	profileLearner service.ProfileLearner
	// embedding 语义检索服务（issue #23）：语义搜索 / 找相似；未装配时搜索回退关键词、找相似返回 503。
	embedding service.EmbeddingService
	// recommendationSignals 推荐隐式反馈（曝光 / 停留）；未装配时接口返回 503。
	recommendationSignals service.RecommendationSignalService
}

// WithRecommendationSignals 装配推荐曝光 / 停留时长上报服务（迁移 95）。
func (h *EntryHandler) WithRecommendationSignals(signals service.RecommendationSignalService) *EntryHandler {
	h.recommendationSignals = signals
	return h
}

func NewEntryHandler(service service.EntryService, readabilityService service.ReadabilityService, qualityScorer ...service.QualityAutoScorer) *EntryHandler {
	h := &EntryHandler{service: service, readabilityService: readabilityService}
	if len(qualityScorer) > 0 {
		h.qualityScorer = qualityScorer[0]
	}
	return h
}

// WithRecommend 装配推荐视图服务（contentType=recommended 的列表/计数分支用）。
func (h *EntryHandler) WithRecommend(recommend service.RecommendService) *EntryHandler {
	h.recommend = recommend
	return h
}

// WithEmbedding 装配语义检索服务（issue #23：mode=semantic 搜索 + 找相似）。
func (h *EntryHandler) WithEmbedding(embedding service.EmbeddingService) *EntryHandler {
	h.embedding = embedding
	return h
}

// WithProfileLearner 装配自动画像归纳器（推荐视图无画像但有信号时后台触发一次）。
func (h *EntryHandler) WithProfileLearner(learner service.ProfileLearner) *EntryHandler {
	h.profileLearner = learner
	return h
}

func (h *EntryHandler) RegisterRoutes(g *echo.Group) {
	g.GET("/entries", h.List)
	g.GET("/entries/count", h.Count)
	// 注意：/entries/search 必须注册在 /entries/:id 之前，否则会被 :id 吃掉
	g.GET("/entries/search", h.Search)
	// 推荐隐式反馈：曝光批量上报（固定段，必须在 /entries/:id 之前）与单条停留累计。
	g.POST("/entries/impressions", h.RecordImpressions)
	g.POST("/entries/:id/dwell", h.RecordDwell)
	g.GET("/entries/:id/similar", h.Similar)
	g.GET("/entries/:id", h.GetByID)
	g.PATCH("/entries/read", h.UpdateManyReadStatus)
	g.PATCH("/entries/:id/read", h.UpdateReadStatus)
	g.PATCH("/entries/:id/starred", h.UpdateStarredStatus)
	g.POST("/entries/:id/unmute", h.Unmute)
	// 推荐视图 v1 · 阅读反馈信号：打开 / 读完 / 感兴趣 / 不感兴趣（可撤销；后两者 true 时同时标已读）。
	g.POST("/entries/:id/open", h.MarkOpened)
	g.POST("/entries/:id/read-complete", h.MarkReadComplete)
	g.POST("/entries/:id/interested", h.MarkInterested)
	g.POST("/entries/:id/not-interested", h.MarkNotInterested)
	g.POST("/entries/:id/more-like", h.MarkMoreLike)
	g.POST("/entries/:id/fetch-readable", h.FetchReadable)
	g.POST("/entries/:id/quality/rescore", h.RescoreQuality)
	g.GET("/entries/:id/original-site", h.OriginalSite)
	g.POST("/entries/mark-read", h.MarkAllAsRead)
	g.DELETE("/entries/readability-cache", h.ClearReadabilityCache)
	g.DELETE("/entries/cache", h.ClearEntryCache)
	g.GET("/unread-counts", h.GetUnreadCounts)
	g.GET("/starred-count", h.GetStarredCount)
	// 音频播客（issue #13）：收听进度（列表进度条 + 断点续播）。
	g.GET("/podcast/progress", h.ListPodcastProgress)
	g.PUT("/podcast/progress/:entryId", h.SavePodcastProgress)
	// 智能文件夹：展开「保存筛选视图」时取该视图当前匹配到的订阅列表（动态聚合）。
	g.GET("/views/:id/matched-feeds", h.ViewMatchedFeeds)
}

type entryResponse struct {
	ID              string  `json:"id"`
	FeedID          string  `json:"feedId"`
	Title           *string `json:"title,omitempty"`
	URL             *string `json:"url,omitempty"`
	Content         *string `json:"content,omitempty"`
	ReadableContent *string `json:"readableContent,omitempty"`
	ThumbnailURL    *string `json:"thumbnailUrl,omitempty"`
	Author          *string `json:"author,omitempty"`
	PublishedAt     *string `json:"publishedAt,omitempty"`
	Read            bool    `json:"read"`
	Starred         bool    `json:"starred"`
	// Muted 条目是被过滤规则静音的（列表默认隐藏，可在「已静音」里回看）。
	Muted  bool `json:"muted"`
	Folded bool `json:"folded"`
	// 阅读反馈信号（推荐视图 v1）：感兴趣 / 不感兴趣 / 读完 / 最近打开时间 / 累计打开次数。
	Interested    bool    `json:"interested"`
	NotInterested bool    `json:"notInterested"`
	ReadCompleted bool    `json:"readCompleted"`
	MoreLike      bool    `json:"moreLike"`
	OpenedAt      *string `json:"openedAt,omitempty"`
	OpenCount     int     `json:"openCount"`
	FilterID      *string `json:"filterId,omitempty"`
	// AutoTranslate / AutoSummary：规则动作 translate/summarize 打的条目级标记 ——
	// 打开这条时自动翻译 / 自动摘要（前端与订阅级、全局设置取「或」）。
	AutoTranslate bool `json:"autoTranslate"`
	AutoSummary   bool `json:"autoSummary"`
	// 播客/音频媒体（issue #13）：RSS enclosure 与时长，普通文章条目为空。
	EnclosureURL    *string `json:"enclosureUrl,omitempty"`
	EnclosureType   *string `json:"enclosureType,omitempty"`
	DurationSeconds *int    `json:"durationSeconds,omitempty"`
	// HasTranscript：该播客单集在 RSS 里声明了 <podcast:transcript>（列表字幕角标）。
	HasTranscript bool   `json:"hasTranscript,omitempty"`
	CreatedAt     string `json:"createdAt"`
	UpdatedAt     string `json:"updatedAt"`
	// Snippet 仅搜索结果里出现：命中关键词的正文片段（search 接口用）。
	Snippet string `json:"snippet,omitempty"`
	// Similarity 仅语义搜索 / 找相似结果出现：余弦相似度（1 - 距离，0–1，越大越像）。
	Similarity *float64 `json:"similarity,omitempty"`
}

type readableContentResponse struct {
	ReadableContent string `json:"readableContent"`
}

type entryListResponse struct {
	Entries []entryResponse `json:"entries"`
	HasMore bool            `json:"hasMore"`
	// Total 仅搜索接口填（命中总数，供前端分页/「共 N 条」）；列表接口不填，序列化为 0 但前端忽略。
	Total int `json:"total"`
	// ProviderHits 插件搜索扩展来源补充命中（search.provider）；仅搜索接口填。
	ProviderHits []plugin.SearchHit `json:"providerHits,omitempty"`
	// Mode 搜索实际生效的模式：semantic（语义）/ keyword（关键词）；仅搜索接口填。
	Mode string `json:"mode,omitempty"`
	// Degraded 请求语义搜索但不可用、已回退关键词时为 true；DegradedCode / DegradedReason 说明原因。
	Degraded       bool   `json:"degraded,omitempty"`
	DegradedCode   string `json:"degradedCode,omitempty"`
	DegradedReason string `json:"degradedReason,omitempty"`
}

type entryCountResponse struct {
	Count int `json:"count"`
	// FeedCounts 仅推荐视图计数返回：当前推荐范围内各订阅的条数（第一栏只列参与推荐的订阅）。
	FeedCounts map[string]int `json:"feedCounts,omitempty"`
}

// recommendEntryResponse 推荐列表条目：基础条目字段 + 挂载在该条目上的理由。
type recommendEntryResponse struct {
	entryResponse
	Reasons []service.RecommendReason `json:"reasons,omitempty"`
}

// recommendMeta 推荐视图顶层画像/打分元信息（仅 recommended 响应输出）。
type recommendMeta struct {
	Decided        int  `json:"decided"`
	CandidateTotal int  `json:"candidateTotal"`
	Total          int  `json:"total"`
	ProfileEmpty   bool `json:"profileEmpty"`
	Basic          bool `json:"basic"`
}

// recommendListResponse 推荐列表响应：非 recommended 响应不输出 recommendation 字段。
type recommendListResponse struct {
	Entries        []recommendEntryResponse `json:"entries"`
	HasMore        bool                     `json:"hasMore"`
	Total          int                      `json:"total"`
	Recommendation *recommendMeta           `json:"recommendation,omitempty"`
}

type updateReadRequest struct {
	Read bool `json:"read"`
}

type updateManyReadRequest struct {
	Read bool     `json:"read"`
	IDs  []string `json:"ids"`
}

type updateStarredRequest struct {
	Starred bool `json:"starred"`
}

// notInterestedRequest 「不感兴趣」入参；value 为指针，缺字段时判 400。
type notInterestedRequest struct {
	Value *bool `json:"value"`
}

type moreLikeRequest struct {
	Value *bool `json:"value"`
}

type openEntryResponse struct {
	EntryID   string `json:"entryId"`
	OpenCount int    `json:"openCount"`
	OpenedAt  string `json:"openedAt"`
}

type readCompleteResponse struct {
	EntryID       string `json:"entryId"`
	ReadCompleted bool   `json:"readCompleted"`
	Read          bool   `json:"read"`
}

type notInterestedResponse struct {
	EntryID       string `json:"entryId"`
	NotInterested bool   `json:"notInterested"`
}

type interestedResponse struct {
	EntryID    string `json:"entryId"`
	Interested bool   `json:"interested"`
}

type moreLikeResponse struct {
	EntryID  string `json:"entryId"`
	MoreLike bool   `json:"moreLike"`
}

type starredCountResponse struct {
	Count int `json:"count"`
}

// viewMatchedFeedItem 某订阅在当前视图下命中的条目数（feedId 字符串化，对齐前端大整数惯例）。
type viewMatchedFeedItem struct {
	FeedID    string `json:"feedId"`
	FeedTitle string `json:"feedTitle"`
	Count     int    `json:"count"`
}

// viewMatchedFeedsResponse 某视图当前匹配到的订阅列表（只含 count>0 的订阅）。
type viewMatchedFeedsResponse struct {
	Feeds []viewMatchedFeedItem `json:"feeds"`
}

type entryClearResponse struct {
	Deleted int64 `json:"deleted"`
}

type markAllReadRequest struct {
	FeedID      *string `json:"feedId,omitempty"`
	FolderID    *string `json:"folderId,omitempty"`
	ContentType *string `json:"contentType,omitempty"`
	// 保存筛选视图 / 已静音 / 星标视图的「全部标为已读」必须与列表同口径，
	// 否则星标视图会把整个内容类型都标已读（审查 P1-1 / P2-5）。
	ViewID      *string `json:"viewId,omitempty"`
	StarredOnly bool    `json:"starredOnly,omitempty"`
	MutedOnly   bool    `json:"mutedOnly,omitempty"`
}

type unreadCountsResponse struct {
	Counts map[string]int `json:"counts"`
}

func parseEntryIDList(rawIDs []string) ([]int64, string) {
	if len(rawIDs) == 0 {
		return nil, "ids required"
	}
	if len(rawIDs) > maxEntryReadBatchIDs {
		return nil, "too many ids"
	}

	ids := make([]int64, 0, len(rawIDs))
	seen := make(map[int64]struct{}, len(rawIDs))
	for _, rawID := range rawIDs {
		id, err := strconv.ParseInt(rawID, 10, 64)
		if err != nil || id <= 0 {
			return nil, "invalid id"
		}
		if _, ok := seen[id]; ok {
			continue
		}
		seen[id] = struct{}{}
		ids = append(ids, id)
	}

	return ids, ""
}

// Search godoc
// @Summary Search entries
// @Description Search entries by keyword with pagination, scope filters and relevance snippets (search_text based)
// @Tags entries
// @Produce json
// @Param q query string true "search keyword"
// @Param limit query int false "max results (default 30, max 100)"
// @Param offset query int false "offset for pagination (default 0, must be >= 0)"
// @Param feedId query int false "only search within a feed"
// @Param unreadOnly query bool false "only unread entries (true/1)"
// @Param starredOnly query bool false "only starred entries (true/1)"
// @Success 200 {object} entryListResponse
// @Failure 400 {object} errorResponse
// @Router /api/entries/search [get]
func (h *EntryHandler) Search(c echo.Context) error {
	keyword := strings.TrimSpace(c.QueryParam("q"))
	if keyword == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "q is required"})
	}

	limit := 30
	if raw := c.QueryParam("limit"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed > 0 && parsed <= 100 {
			limit = parsed
		}
	}

	offset := 0
	if raw := c.QueryParam("offset"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed > 0 {
			offset = parsed
		}
	}

	var feedID *int64
	if raw := c.QueryParam("feedId"); raw != "" {
		if parsed, err := strconv.ParseInt(raw, 10, 64); err == nil && parsed > 0 {
			feedID = &parsed
		}
	}
	unreadOnly := parseBoolQuery(c.QueryParam("unreadOnly"))
	starredOnly := parseBoolQuery(c.QueryParam("starredOnly"))

	// mode=semantic（issue #23）：先走向量语义检索；任何不可用 / 失败都回退关键词并标 degraded，
	// 让搜索框在未配置或上游抖动时仍然可用。
	requestedMode := strings.ToLower(strings.TrimSpace(c.QueryParam("mode")))
	degradedCode, degradedReason := "", ""
	if requestedMode == "semantic" {
		if h.embedding == nil {
			degradedCode, degradedReason = "unavailable", "语义检索服务未启用"
		} else {
			semanticResult, semanticErr := h.embedding.Search(c.Request().Context(), service.SemanticSearchParams{
				Query:       keyword,
				Limit:       limit,
				Offset:      offset,
				FeedID:      feedID,
				UnreadOnly:  unreadOnly,
				StarredOnly: starredOnly,
			})
			if semanticErr == nil {
				response := entryListResponse{
					Entries: make([]entryResponse, len(semanticResult.Hits)),
					HasMore: offset+len(semanticResult.Hits) < semanticResult.Total,
					Total:   semanticResult.Total,
					Mode:    "semantic",
				}
				for i, hit := range semanticResult.Hits {
					entryResp := toEntryResponse(hit.Entry)
					score := hit.Score
					entryResp.Similarity = &score
					response.Entries[i] = entryResp
				}
				// 插件搜索扩展来源补充命中（search.provider）：语义档同样回填，不因走向量而丢失。
				if ext, ok := h.service.(interface {
					SearchProviderHits(context.Context, string) []plugin.SearchHit
				}); ok {
					response.ProviderHits = ext.SearchProviderHits(c.Request().Context(), keyword)
				}
				return c.JSON(http.StatusOK, response)
			}
			degradedCode = service.EmbeddingErrorReason(semanticErr)
			if degradedCode == "" {
				degradedCode = "search_failed"
			}
			degradedReason = semanticErr.Error()
			logger.Warn("semantic search unavailable, falling back to keyword", "module", "handler", "action", "search", "resource", "entry", "result", "degraded", "reason", degradedReason)
		}
	}

	result, err := h.service.SearchEntries(c.Request().Context(), service.EntrySearchParams{
		Keyword:         keyword,
		Limit:           limit,
		Offset:          offset,
		FeedID:          feedID,
		UnreadOnly:      unreadOnly,
		StarredOnly:     starredOnly,
		PrioritizeTitle: true,
	})
	if err != nil {
		logger.Error("entry search failed", "module", "handler", "action", "search", "resource", "entry", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}

	response := entryListResponse{
		Entries: make([]entryResponse, len(result.Hits)),
		HasMore: offset+len(result.Hits) < result.Total,
		Total:   result.Total,
		// ProviderHits 插件搜索扩展来源补充命中（本地条目之外）。
		ProviderHits: result.ProviderHits,
		Mode:         "keyword",
	}
	if requestedMode == "semantic" {
		response.Degraded = true
		response.DegradedCode = degradedCode
		response.DegradedReason = degradedReason
	}
	for i, hit := range result.Hits {
		entryResp := toEntryResponse(hit.Entry)
		entryResp.Snippet = hit.Snippet
		response.Entries[i] = entryResp
	}

	return c.JSON(http.StatusOK, response)
}

// similarErrorResponse 找相似接口的错误响应（code 为机器可读原因：not_configured / stale / empty / not_found ...）。
type similarErrorResponse struct {
	Error string `json:"error"`
	Code  string `json:"code,omitempty"`
}

// Similar 找与某条相似的条目（issue #23）。
//
// @Summary Find similar entries
// @Description Semantic similarity lookup for one entry (cosine KNN over the embedding index)
// @Tags entries
// @Produce json
// @Param id path int true "Entry ID"
// @Param limit query int false "Max results (default 10, max 50)"
// @Success 200 {object} entryListResponse
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Failure 409 {object} similarErrorResponse
// @Failure 503 {object} similarErrorResponse
// @Router /entries/{id}/similar [get]
func (h *EntryHandler) Similar(c echo.Context) error {
	entryID, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || entryID <= 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entry id"})
	}
	limit := 10
	if raw := c.QueryParam("limit"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed > 0 {
			limit = parsed
		}
	}
	if limit > 50 {
		limit = 50
	}
	if h.embedding == nil {
		return c.JSON(http.StatusServiceUnavailable, similarErrorResponse{Error: "语义检索不可用：服务未启用", Code: "unavailable"})
	}
	result, err := h.embedding.Similar(c.Request().Context(), entryID, limit)
	if err != nil {
		code := service.EmbeddingErrorReason(err)
		status := http.StatusServiceUnavailable
		switch code {
		case "not_found":
			status = http.StatusNotFound
		case "empty_query", "empty_text":
			status = http.StatusBadRequest
		case "stale", "empty", "not_configured":
			status = http.StatusConflict
		}
		if code == "" {
			code = "search_failed"
		}
		return c.JSON(status, similarErrorResponse{Error: err.Error(), Code: code})
	}
	response := entryListResponse{
		Entries: make([]entryResponse, len(result.Hits)),
		HasMore: len(result.Hits) < result.Total,
		Total:   result.Total,
		Mode:    "semantic",
	}
	for i, hit := range result.Hits {
		entryResp := toEntryResponse(hit.Entry)
		score := hit.Score
		entryResp.Similarity = &score
		response.Entries[i] = entryResp
	}
	return c.JSON(http.StatusOK, response)
}

// parseBoolQuery 把查询参数解析成 bool：接受 "true"/"1"（大小写不敏感），其余视为 false。
func parseBoolQuery(raw string) bool {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "true", "1":
		return true
	default:
		return false
	}
}

// isFoldedOnlyQuery 判断是否请求「只看规则折叠条目」（兼容早期 folded=1/true 写法）。
func isFoldedOnlyQuery(c echo.Context) bool {
	return c.QueryParam("foldedOnly") == "true" ||
		c.QueryParam("folded") == "1" ||
		c.QueryParam("folded") == "true"
}

// List returns a list of entries.
// @Summary List entries
// @Description Get a list of entries with optional filters and pagination
// @Tags entries
// @Produce json
// @Param feedId query int false "Filter by feed ID"
// @Param folderId query int false "Filter by folder ID"
// @Param contentType query string false "Filter by content type (article, picture, video, notification, social, podcast, recommended, allview). allview = no content-type filter (all content types). recommended + starredOnly=true returns plain starred entries across all content types (used by the starred view opened from recommended)."
// @Param unreadOnly query bool false "Only return unread entries (for recommended: false returns all 7-day entries)"
// @Param starredOnly query bool false "Only return starred entries"
// @Param includeMuted query bool false "Include entries muted by filter rules"
// @Param mutedOnly query bool false "Only return entries muted by filter rules"
// @Param foldedOnly query bool false "Only return entries folded by filter rules (for recommended: 7-day recommended-scope folded entries)"
// @Param limit query int false "Limit the number of entries (default 50)"
// @Param offset query int false "Offset for pagination"
// @Success 200 {object} entryListResponse
// @Failure 400 {object} errorResponse
// @Router /entries [get]
func (h *EntryHandler) List(c echo.Context) error {
	rawContentType := strings.TrimSpace(c.QueryParam("contentType"))
	starredOnly := parseBoolQuery(c.QueryParam("starredOnly"))
	// 推荐视图 v1：contentType=recommended 走独立推荐服务；feedId/folderId 用于第一栏选中订阅/文件夹时
	// 在推荐候选内做范围过滤（folderId 覆盖整棵子树），其余筛选不参与。
	// 例外：starredOnly（从推荐视图点星标进入 /starred?type=recommended）——推荐混合全部内容类型，
	// 星标视图不能落到推荐候选上，走普通星标列表（不加 contentType 过滤 = 全部星标）。
	// 折叠页脚（foldedOnly=true）走「推荐候选被规则折叠」专用查询（7 天窗、排除静音/已反馈）。
	if rawContentType == "recommended" && !starredOnly {
		if isFoldedOnlyQuery(c) {
			return h.listRecommendedFolded(c)
		}
		return h.listRecommended(c)
	}

	params := service.EntryListParams{
		Limit:  50,
		Offset: 0,
	}

	if raw := c.QueryParam("feedId"); raw != "" {
		id, err := strconv.ParseInt(raw, 10, 64)
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid feedId"})
		}
		params.FeedID = &id
	}

	if raw := c.QueryParam("folderId"); raw != "" {
		id, err := strconv.ParseInt(raw, 10, 64)
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid folderId"})
		}
		params.FolderID = &id
	}

	// viewId：按「保存筛选视图」取条目（作用域与条件都在视图里）
	if raw := c.QueryParam("viewId"); raw != "" {
		id, err := strconv.ParseInt(raw, 10, 64)
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid viewId"})
		}
		params.ViewID = &id
	}

	// allview（前端新增一级「全部视图」）等同不传 contentType（全部内容类型）；recommended 单独处理，
	// 能走到这里只可能是 starredOnly=true（推荐视图拉星标：推荐混合全部内容类型，按全部星标处理）。
	if rawContentType == "recommended" {
		// 推荐视图拉星标：按全部星标处理，不设 ContentType。
	} else if contentType, ok := parseContentTypeFilter(rawContentType); !ok {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid contentType"})
	} else {
		params.ContentType = contentType
	}

	if c.QueryParam("unreadOnly") == "true" {
		params.UnreadOnly = true
	}

	if starredOnly {
		params.StarredOnly = true
	}

	if c.QueryParam("hasThumbnail") == "true" {
		params.HasThumbnail = true
	}

	// 被规则静音的条目默认隐藏；includeMuted 表示「连静音一起显示」，mutedOnly 表示「只看静音的」
	if c.QueryParam("includeMuted") == "true" {
		params.IncludeMuted = true
	}
	if c.QueryParam("mutedOnly") == "true" {
		params.MutedOnly = true
		params.IncludeMuted = true
	}
	// 被规则折叠的条目默认隐藏；foldedOnly 只看折叠的（列表底部「查看折叠」展开）
	if isFoldedOnlyQuery(c) {
		params.FoldedOnly = true
	}

	if raw := c.QueryParam("limit"); raw != "" {
		limit, err := strconv.Atoi(raw)
		if err == nil && limit > 0 && limit <= 100 {
			params.Limit = limit
		}
	}

	if raw := c.QueryParam("offset"); raw != "" {
		offset, err := strconv.Atoi(raw)
		if err == nil && offset >= 0 {
			params.Offset = offset
		}
	}

	// Request one extra to determine if there are more results
	queryParams := params
	queryParams.Limit = params.Limit + 1

	entries, err := h.service.List(c.Request().Context(), queryParams)
	if err != nil {
		logger.Error("entry list failed", "module", "handler", "action", "list", "resource", "entry", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}

	// Determine hasMore by checking if we got more than requested
	hasMore := len(entries) > params.Limit
	if hasMore {
		entries = entries[:params.Limit] // Trim to requested limit
	}

	response := entryListResponse{
		Entries: make([]entryResponse, len(entries)),
		HasMore: hasMore,
	}
	for i, e := range entries {
		response.Entries[i] = toEntryResponse(e)
	}

	return c.JSON(http.StatusOK, response)
}

// parseRecommendPaging 解析推荐列表分页参数：limit 默认 50、最多 100；offset >= 0。
func parseRecommendPaging(c echo.Context) (limit, offset int) {
	limit = 50
	if raw := c.QueryParam("limit"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed > 0 && parsed <= 100 {
			limit = parsed
		}
	}
	offset = 0
	if raw := c.QueryParam("offset"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed >= 0 {
			offset = parsed
		}
	}
	return limit, offset
}

// parseRecommendQuery 解析推荐列表/计数的查询条件：unreadOnly + 可选的 feedId / folderId（第一栏范围）。
func parseRecommendQuery(c echo.Context) (service.RecommendQuery, error) {
	query := service.RecommendQuery{
		UnreadOnly: parseBoolQuery(c.QueryParam("unreadOnly")),
		Refresh:    parseBoolQuery(c.QueryParam("refresh")),
	}
	if raw := c.QueryParam("feedId"); raw != "" {
		id, err := strconv.ParseInt(raw, 10, 64)
		if err != nil {
			return query, errors.New("invalid feedId")
		}
		query.FeedID = &id
	}
	if raw := c.QueryParam("folderId"); raw != "" {
		id, err := strconv.ParseInt(raw, 10, 64)
		if err != nil {
			return query, errors.New("invalid folderId")
		}
		query.FolderID = &id
	}
	return query, nil
}

// listRecommended 推荐视图列表：limit 默认 50、最多 100；返回挂载理由的条目 + 顶层推荐元信息。
func (h *EntryHandler) listRecommended(c echo.Context) error {
	if h.recommend == nil {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "recommend service unavailable"})
	}
	query, queryErr := parseRecommendQuery(c)
	if queryErr != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: queryErr.Error()})
	}
	limit, offset := parseRecommendPaging(c)

	result, err := h.recommend.ListRecommended(c.Request().Context(), limit, offset, query)
	if err != nil {
		logger.Error("recommend list failed", "module", "handler", "action", "list", "resource", "entry", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}

	entries := make([]recommendEntryResponse, len(result.Entries))
	for i, e := range result.Entries {
		entries[i] = recommendEntryResponse{
			entryResponse: toEntryResponse(e),
			Reasons:       result.Reasons[e.ID],
		}
	}

	if h.profileLearner != nil {
		// 进入推荐视图时做一次自动学习检查：无画像但有信号 / 超过 24h 且有新信号会自动重学（内部有 in-flight / 冷却去重）。
		h.profileLearner.TriggerLearnIfNeeded(c.Request().Context())
	}

	return c.JSON(http.StatusOK, recommendListResponse{
		Entries: entries,
		HasMore: offset+len(result.Entries) < result.Total,
		Total:   result.Total,
		Recommendation: &recommendMeta{
			Decided:        result.Decided,
			CandidateTotal: result.CandidateTotal,
			Total:          result.Total,
			ProfileEmpty:   result.ProfileEmpty,
			Basic:          result.Basic,
		},
	})
}

// listRecommendedFolded 推荐视图折叠页脚：只返回推荐候选口径（7 天窗、未静音、未标 interested/not_interested）
// 下被自动化规则折叠的条目（folded=1，不要求 read=0）；普通 entryListResponse，不分页上限与推荐列表一致。
func (h *EntryHandler) listRecommendedFolded(c echo.Context) error {
	if h.recommend == nil {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "recommend service unavailable"})
	}
	limit, offset := parseRecommendPaging(c)
	result, err := h.recommend.ListRecommendedFolded(c.Request().Context(), limit, offset)
	if err != nil {
		logger.Error("recommend folded list failed", "module", "handler", "action", "list", "resource", "entry", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}
	entries := make([]entryResponse, len(result.Entries))
	for i, e := range result.Entries {
		entries[i] = toEntryResponse(e)
	}
	return c.JSON(http.StatusOK, entryListResponse{
		Entries: entries,
		HasMore: offset+len(result.Entries) < result.Total,
		Total:   result.Total,
	})
}

// Count returns the total number of entries matching the same filters as List.
// @Summary Count entries
// @Description Get the total number of entries matching the list filters (no pagination).
// @Tags entries
// @Produce json
// @Param feedId query int false "Feed ID"
// @Param folderId query int false "Folder ID"
// @Param viewId query int false "Saved view ID"
// @Param contentType query string false "Content type (article, picture, video, notification, social, podcast, recommended, allview); allview = no content-type filter (all content types); recommended + starredOnly=true counts plain starred entries across all content types"
// @Param unreadOnly query bool false "Unread only (for recommended: false returns all 7-day entries)"
// @Param starredOnly query bool false "Starred only"
// @Param hasThumbnail query bool false "Has thumbnail"
// @Param includeMuted query bool false "Include muted"
// @Param mutedOnly query bool false "Muted only"
// @Param foldedOnly query bool false "Folded only (for recommended: 7-day recommended-scope folded entries)"
// @Success 200 {object} entryCountResponse
// @Failure 400 {object} errorResponse
// @Failure 500 {object} errorResponse
// @Router /entries/count [get]
func (h *EntryHandler) Count(c echo.Context) error {
	rawContentType := strings.TrimSpace(c.QueryParam("contentType"))
	starredOnly := parseBoolQuery(c.QueryParam("starredOnly"))
	// 推荐视图 v1：候选总数走独立推荐服务（切换器角标用）。
	// 折叠页脚（foldedOnly=true）走「推荐候选被规则折叠」专用计数，与列表同口径。
	// 与 List 同口径：starredOnly 来自推荐视图时按普通星标计数，不落推荐分支。
	if rawContentType == "recommended" && !starredOnly {
		if h.recommend == nil {
			return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "recommend service unavailable"})
		}
		if isFoldedOnlyQuery(c) {
			total, err := h.recommend.CountRecommendedFolded(c.Request().Context())
			if err != nil {
				logger.Error("recommend folded count failed", "module", "handler", "action", "count", "resource", "entry", "result", "failed", "error", err)
				return writeServiceError(c, err)
			}
			return c.JSON(http.StatusOK, entryCountResponse{Count: total})
		}
		query, queryErr := parseRecommendQuery(c)
		if queryErr != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: queryErr.Error()})
		}
		result, err := h.recommend.CountRecommended(c.Request().Context(), query)
		if err != nil {
			logger.Error("recommend count failed", "module", "handler", "action", "count", "resource", "entry", "result", "failed", "error", err)
			return writeServiceError(c, err)
		}
		feedCounts := make(map[string]int, len(result.FeedCounts))
		for feedID, count := range result.FeedCounts {
			feedCounts[strconv.FormatInt(feedID, 10)] = count
		}
		return c.JSON(http.StatusOK, entryCountResponse{Count: result.Total, FeedCounts: feedCounts})
	}

	params := service.EntryListParams{}
	if raw := c.QueryParam("feedId"); raw != "" {
		id, err := strconv.ParseInt(raw, 10, 64)
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid feedId"})
		}
		params.FeedID = &id
	}
	if raw := c.QueryParam("folderId"); raw != "" {
		id, err := strconv.ParseInt(raw, 10, 64)
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid folderId"})
		}
		params.FolderID = &id
	}
	if raw := c.QueryParam("viewId"); raw != "" {
		id, err := strconv.ParseInt(raw, 10, 64)
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid viewId"})
		}
		params.ViewID = &id
	}
	// allview（前端新增一级「全部视图」）等同不传 contentType（全部内容类型）；recommended 单独处理，
	// 能走到这里只可能是 starredOnly=true（推荐视图拉星标：推荐混合全部内容类型，按全部星标处理）。
	if rawContentType == "recommended" {
		// 推荐视图拉星标：按全部星标处理，不设 ContentType。
	} else if contentType, ok := parseContentTypeFilter(rawContentType); !ok {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid contentType"})
	} else {
		params.ContentType = contentType
	}
	if c.QueryParam("unreadOnly") == "true" {
		params.UnreadOnly = true
	}
	if starredOnly {
		params.StarredOnly = true
	}
	if c.QueryParam("hasThumbnail") == "true" {
		params.HasThumbnail = true
	}
	if c.QueryParam("includeMuted") == "true" {
		params.IncludeMuted = true
	}
	if c.QueryParam("mutedOnly") == "true" {
		params.MutedOnly = true
		params.IncludeMuted = true
	}
	// 被规则折叠的条目默认隐藏；foldedOnly 只看折叠的（列表底部「查看折叠」展开）
	if isFoldedOnlyQuery(c) {
		params.FoldedOnly = true
	}
	total, err := h.service.Count(c.Request().Context(), params)
	if err != nil {
		logger.Error("entry count failed", "module", "handler", "action", "count", "resource", "entry", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, entryCountResponse{Count: total})
}

// GetByID returns an entry by its ID.
// @Summary Get entry
// @Description Get a single entry by its ID
// @Tags entries
// @Produce json
// @Param id path int true "Entry ID"
// @Success 200 {object} entryResponse
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /entries/{id} [get]
func (h *EntryHandler) GetByID(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}

	entry, err := h.service.GetByID(c.Request().Context(), id)
	if err != nil {
		logger.Warn("entry get failed", "module", "handler", "action", "fetch", "resource", "entry", "result", "failed", "entry_id", id, "error", err)
		return writeServiceError(c, err)
	}

	logger.Debug("entry fetched", "module", "handler", "action", "fetch", "resource", "entry", "result", "ok", "entry_id", id)
	return c.JSON(http.StatusOK, toEntryResponse(entry))
}

// UpdateReadStatus updates the read status of an entry.
// @Summary Update read status
// @Description Mark an entry as read or unread
// @Tags entries
// @Accept json
// @Produce json
// @Param id path int true "Entry ID"
// @Param read body updateReadRequest true "Read status"
// @Success 204 "No Content"
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /entries/{id}/read [patch]
func (h *EntryHandler) UpdateReadStatus(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}

	var req updateReadRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}

	if err := h.service.MarkAsRead(c.Request().Context(), id, req.Read); err != nil {
		logger.Error("entry read status update failed", "module", "handler", "action", "update", "resource", "entry", "result", "failed", "entry_id", id, "read", req.Read, "error", err)
		return writeServiceError(c, err)
	}

	logger.Info("entry read status updated", "module", "handler", "action", "update", "resource", "entry", "result", "ok", "entry_id", id, "read", req.Read)
	return c.NoContent(http.StatusNoContent)
}

// UpdateManyReadStatus updates the read status of multiple entries.
// @Summary Update read status for entries
// @Description Mark entries as read or unread by ID list
// @Tags entries
// @Accept json
// @Produce json
// @Param read body updateManyReadRequest true "Read status for entries"
// @Success 204 "No Content"
// @Failure 400 {object} errorResponse
// @Router /entries/read [patch]
func (h *EntryHandler) UpdateManyReadStatus(c echo.Context) error {
	var req updateManyReadRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	ids, validationError := parseEntryIDList(req.IDs)
	if validationError != "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: validationError})
	}

	if err := h.service.MarkManyAsRead(c.Request().Context(), ids, req.Read); err != nil {
		logger.Error("entries read status update failed", "module", "handler", "action", "update", "resource", "entry", "result", "failed", "count", len(ids), "read", req.Read, "error", err)
		return writeServiceError(c, err)
	}

	logger.Info("entries read status updated", "module", "handler", "action", "update", "resource", "entry", "result", "ok", "count", len(ids), "read", req.Read)
	return c.NoContent(http.StatusNoContent)
}

// FetchReadable fetches the readable content from the original URL.
// @Summary Fetch readable content
// @Description Extract readable content from the entry's original URL using readability
// @Tags entries
// @Produce json
// @Param id path int true "Entry ID"
// @Success 200 {object} readableContentResponse
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /entries/{id}/fetch-readable [post]
func (h *EntryHandler) FetchReadable(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}

	var content string
	if force := c.QueryParam("force"); force == "1" || force == "true" {
		content, err = h.readabilityService.FetchReadableContentForce(c.Request().Context(), id)
	} else {
		content, err = h.readabilityService.FetchReadableContent(c.Request().Context(), id)
	}
	if err != nil {
		if errors.Is(err, service.ErrNotFound) {
			logger.Warn("readability fetch failed", "module", "handler", "action", "fetch", "resource", "entry", "result", "failed", "entry_id", id, "error", "not found")
			return c.JSON(http.StatusNotFound, errorResponse{Error: "entry not found"})
		}
		if errors.Is(err, service.ErrInvalid) {
			logger.Warn("readability fetch failed", "module", "handler", "action", "fetch", "resource", "entry", "result", "failed", "entry_id", id, "error", "invalid content")
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "no URL or empty content"})
		}
		logger.Error("readability fetch failed", "module", "handler", "action", "fetch", "resource", "entry", "result", "failed", "entry_id", id, "error", err)
		// Return the actual error message
		return c.JSON(http.StatusBadGateway, errorResponse{Error: err.Error()})
	}

	logger.Info("readability fetched", "module", "handler", "action", "fetch", "resource", "entry", "result", "ok", "entry_id", id)
	// 只有显式 rescore=1（用户点按钮）才在抓到全文后重打质量分；后台预载不带该参数，不会自动重打分。
	if c.QueryParam("rescore") == "1" && h.qualityScorer != nil {
		go h.qualityScorer.RescoreEntryAsync(context.WithoutCancel(c.Request().Context()), id)
		logger.Info("entry rescore after readable fetch", "module", "handler", "action", "rescore", "resource", "ai_quality", "result", "triggered", "entry_id", id)
	}
	return c.JSON(http.StatusOK, readableContentResponse{ReadableContent: content})
}

// RescoreQuality 用户手动「重新打分」：忽略“获取全文后重打分”开关，直接对当前条目重打分。
// @Summary Rescore entry AI quality
// @Description Re-run AI quality scoring for one entry (manual button in reader toolbar)
// @Tags entries
// @Produce json
// @Param id path int true "Entry ID"
// @Success 202 {object} map[string]string
// @Failure 400 {object} errorResponse
// @Router /entries/{id}/quality/rescore [post]
func (h *EntryHandler) RescoreQuality(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	if h.qualityScorer != nil {
		h.qualityScorer.RescoreEntryNowAsync(context.WithoutCancel(c.Request().Context()), id)
	}
	logger.Info("entry manual rescore requested", "module", "handler", "action", "rescore", "resource", "ai_quality", "result", "triggered", "entry_id", id)
	return c.JSON(http.StatusAccepted, map[string]string{"status": "accepted"})
}

// OriginalSite 返回一份可由 Krss 同源托管的原站 HTML（仅插件声明接管的站点）。
// 被接管的站点通常发 X-Frame-Options / CSP 拒绝内嵌，这里由后端抓取、交给命中插件渲染后回给 iframe。
// @Summary Original site proxy
// @Description Render original site HTML for iframe embedding (plugin-backed hosts only)
// @Tags entries
// @Produce html
// @Param id path int true "Entry ID"
// @Success 200 {string} string "HTML"
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /entries/{id}/original-site [get]
func (h *EntryHandler) OriginalSite(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	html, err := h.readabilityService.FetchOriginalSite(c.Request().Context(), id)
	if err != nil {
		if errors.Is(err, service.ErrNotFound) {
			return c.JSON(http.StatusNotFound, errorResponse{Error: "entry not found"})
		}
		if errors.Is(err, service.ErrInvalid) {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "original site not supported"})
		}
		// 不回显 err.Error()：避免把内部 host / 路径 / 网络细节泄漏给前端（B 审查 P2）。
		logger.Warn("original site fetch failed", "module", "handler", "action", "original_site", "resource", "entry", "result", "failed", "entry_id", id, "error", err)
		return c.JSON(http.StatusBadGateway, errorResponse{Error: "original site fetch failed"})
	}
	// 同源托管插件产出的原站 HTML：CSP sandbox 保留同源（否则 iframe 内带鉴权的
	// /api/proxy/image 子资源请求不发 cookie，图片全 401）但禁止脚本，叠加服务端净化与
	// 去掉 allow-scripts 后的 iframe sandbox，三层兜底（安全审查 P1-1）。
	hdr := c.Response().Header()
	hdr.Set("Content-Security-Policy", originalSiteCSP)
	hdr.Set("X-Content-Type-Options", "nosniff")
	hdr.Set("Referrer-Policy", "no-referrer")
	hdr.Set("Cache-Control", "no-store")
	return c.Blob(http.StatusOK, "text/html; charset=utf-8", []byte(html))
}

// originalSiteCSP 原站代理响应的 CSP：不加载任何脚本，不允许嵌套框架 / 插件 / 表单；
// sandbox 指令保留 allow-same-origin（同源图片代理依赖 cookie 鉴权），但 CSP script-src 'none'
// 与 iframe sandbox 去掉 allow-scripts 双重保证文档内任何脚本都不能执行。
const originalSiteCSP = "default-src 'none'; " +
	"img-src https: http: data:; " +
	"style-src 'unsafe-inline' https: http:; " +
	"font-src https: http: data:; " +
	"media-src https: http: data:; " +
	"script-src 'none'; object-src 'none'; frame-src 'none'; connect-src 'none'; " +
	"form-action 'none'; base-uri 'none'; sandbox allow-same-origin allow-popups"

// MarkAllAsRead marks all entries as read for a feed or folder.
// @Summary Mark all as read
// @Description Mark matching unread entries as read. Plain requests filter by feed, folder or content type; starredOnly, mutedOnly or viewId mark only the entries in that list scope (starred view includes muted starred entries; saved filter views resolve through the same view conditions as the list).
// @Tags entries
// @Accept json
// @Produce json
// @Param request body markAllReadRequest true "Filter criteria"
// @Success 204 "No Content"
// @Failure 400 {object} errorResponse
// @Router /entries/mark-read [post]
func (h *EntryHandler) MarkAllAsRead(c echo.Context) error {
	var req markAllReadRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}

	var feedID, folderID, viewID *int64
	if req.FeedID != nil {
		id, err := strconv.ParseInt(*req.FeedID, 10, 64)
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid feed ID"})
		}
		feedID = &id
	}
	if req.FolderID != nil {
		id, err := strconv.ParseInt(*req.FolderID, 10, 64)
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid folder ID"})
		}
		folderID = &id
	}
	if req.ViewID != nil {
		id, err := strconv.ParseInt(*req.ViewID, 10, 64)
		if err != nil || id <= 0 {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid view ID"})
		}
		viewID = &id
	}

	// Validate contentType if provided；推荐视图是混排内置视图，按推荐候选口径标已读；
	// allview（前端新增一级「全部视图」）等同不传 contentType（全部内容类型）。
	var contentType *string
	if req.ContentType != nil {
		ct := strings.TrimSpace(*req.ContentType)
		if ct == "recommended" {
			contentType = &ct
		} else {
			normalized, ok := parseContentTypeFilter(ct)
			if !ok {
				return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid contentType"})
			}
			contentType = normalized
		}
	}

	var feedIDValue any
	if feedID != nil {
		feedIDValue = *feedID
	}
	var folderIDValue any
	if folderID != nil {
		folderIDValue = *folderID
	}
	var contentTypeValue any
	if contentType != nil {
		contentTypeValue = *contentType
	}

	// 星标 / 已静音 / 保存筛选视图：与列表同口径地只标当前列表里的未读（P1-1 / P2-5）。
	if req.StarredOnly || req.MutedOnly || viewID != nil {
		params := service.EntryListParams{
			FeedID:      feedID,
			FolderID:    folderID,
			ContentType: contentType,
			ViewID:      viewID,
			StarredOnly: req.StarredOnly,
			MutedOnly:   req.MutedOnly,
		}
		if err := h.service.MarkAllAsReadScoped(c.Request().Context(), params); err != nil {
			logger.Error("entries mark all read scoped failed", "module", "handler", "action", "update", "resource", "entry", "result", "failed", "feed_id", feedIDValue, "folder_id", folderIDValue, "content_type", contentTypeValue, "error", err)
			return writeServiceError(c, err)
		}
		logger.Info("entries marked read scoped", "module", "handler", "action", "update", "resource", "entry", "result", "ok", "feed_id", feedIDValue, "folder_id", folderIDValue, "content_type", contentTypeValue, "starred_only", req.StarredOnly, "muted_only", req.MutedOnly)
		return c.NoContent(http.StatusNoContent)
	}

	if err := h.service.MarkAllAsRead(c.Request().Context(), feedID, folderID, contentType); err != nil {
		logger.Error("entries mark all read failed", "module", "handler", "action", "update", "resource", "entry", "result", "failed", "feed_id", feedIDValue, "folder_id", folderIDValue, "content_type", contentTypeValue, "error", err)
		return writeServiceError(c, err)
	}

	logger.Info("entries marked read", "module", "handler", "action", "update", "resource", "entry", "result", "ok", "feed_id", feedIDValue, "folder_id", folderIDValue, "content_type", contentTypeValue)
	return c.NoContent(http.StatusNoContent)
}

// GetUnreadCounts returns unread counts for all feeds.
// @Summary Get unread counts
// @Description Get a map of feed IDs to their respective unread entry counts
// @Tags entries
// @Produce json
// @Success 200 {object} unreadCountsResponse
// @Router /unread-counts [get]
func (h *EntryHandler) GetUnreadCounts(c echo.Context) error {
	counts, err := h.service.GetUnreadCounts(c.Request().Context())
	if err != nil {
		logger.Error("entry unread counts failed", "module", "handler", "action", "list", "resource", "entry", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}

	// Convert int64 keys to string keys for JSON
	stringCounts := make(map[string]int)
	for feedID, count := range counts {
		stringCounts[strconv.FormatInt(feedID, 10)] = count
	}

	return c.JSON(http.StatusOK, unreadCountsResponse{Counts: stringCounts})
}

// UpdateStarredStatus updates the starred status of an entry.
// @Summary Update starred status
// @Description Mark an entry as starred or unstarred
// @Tags entries
// @Accept json
// @Produce json
// @Param id path int true "Entry ID"
// @Param starred body updateStarredRequest true "Starred status"
// @Success 204 "No Content"
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /entries/{id}/starred [patch]
func (h *EntryHandler) UpdateStarredStatus(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}

	var req updateStarredRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}

	if err := h.service.MarkAsStarred(c.Request().Context(), id, req.Starred); err != nil {
		logger.Error("entry starred status update failed", "module", "handler", "action", "update", "resource", "entry", "result", "failed", "entry_id", id, "starred", req.Starred, "error", err)
		return writeServiceError(c, err)
	}

	logger.Info("entry starred status updated", "module", "handler", "action", "update", "resource", "entry", "result", "ok", "entry_id", id, "starred", req.Starred)
	return c.NoContent(http.StatusNoContent)
}

// Unmute clears the mute mark written by a filter rule on a single entry.
// @Summary Unmute entry
// @Description Remove the muted flag (and the owning rule id) from an entry and put it back into the unread flow
// @Tags entries
// @Produce json
// @Param id path int true "Entry ID"
// @Success 204 "No Content"
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /entries/{id}/unmute [post]
func (h *EntryHandler) Unmute(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}

	if err := h.service.Unmute(c.Request().Context(), id); err != nil {
		logger.Error("entry unmute failed", "module", "handler", "action", "update", "resource", "entry", "result", "failed", "entry_id", id, "error", err)
		return writeServiceError(c, err)
	}

	logger.Info("entry unmuted", "module", "handler", "action", "update", "resource", "entry", "result", "ok", "entry_id", id)
	return c.NoContent(http.StatusNoContent)
}

type recordImpressionsRequest struct {
	EntryIDs []string `json:"entryIds"`
}

type recordImpressionsResponse struct {
	Recorded int `json:"recorded"`
}

// RecordImpressions 推荐列表曝光批量上报：一屏一条请求，同一请求内重复 id 去重，单次最多 200 条。
func (h *EntryHandler) RecordImpressions(c echo.Context) error {
	if h.recommendationSignals == nil {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "recommendation signals unavailable"})
	}
	var req recordImpressionsRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request body"})
	}
	ids := make([]int64, 0, len(req.EntryIDs))
	for _, raw := range req.EntryIDs {
		id, err := strconv.ParseInt(strings.TrimSpace(raw), 10, 64)
		if err != nil || id <= 0 {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entry id"})
		}
		ids = append(ids, id)
	}
	recorded, err := h.recommendationSignals.RecordImpressions(c.Request().Context(), ids)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, recordImpressionsResponse{Recorded: recorded})
}

type recordDwellRequest struct {
	DwellMs int64 `json:"dwellMs"`
}

type recordDwellResponse struct {
	Recorded bool `json:"recorded"`
}

// RecordDwell 累计单条条目的详情停留时长（毫秒）；前端仅在页面可见且 30s 内有操作时上报。
func (h *EntryHandler) RecordDwell(c echo.Context) error {
	if h.recommendationSignals == nil {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "recommendation signals unavailable"})
	}
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	var req recordDwellRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request body"})
	}
	if err := h.recommendationSignals.AddDwell(c.Request().Context(), id, req.DwellMs); err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, recordDwellResponse{Recorded: true})
}

// MarkOpened 记录一次详情打开：open_count 累加、opened_at 刷新（每次调用累加计数，幂等语义）。
// @Summary Mark entry opened
// @Description Record an entry detail open (increments open_count, refreshes opened_at)
// @Tags entries
// @Produce json
// @Param id path int true "Entry ID"
// @Success 200 {object} openEntryResponse
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /entries/{id}/open [post]
func (h *EntryHandler) MarkOpened(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	openCount, openedAt, err := h.service.MarkOpened(c.Request().Context(), id)
	if err != nil {
		return writeServiceError(c, err)
	}
	openedAtStr := ""
	if !openedAt.IsZero() {
		openedAtStr = openedAt.UTC().Format(time.RFC3339)
	}
	return c.JSON(http.StatusOK, openEntryResponse{
		EntryID:   strconv.FormatInt(id, 10),
		OpenCount: openCount,
		OpenedAt:  openedAtStr,
	})
}

// MarkReadComplete 标记读完（同时标已读，幂等）。
// @Summary Mark entry read completed
// @Description Mark an entry as read-completed (also marks it read; idempotent)
// @Tags entries
// @Produce json
// @Param id path int true "Entry ID"
// @Success 200 {object} readCompleteResponse
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /entries/{id}/read-complete [post]
func (h *EntryHandler) MarkReadComplete(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	if err := h.service.MarkReadComplete(c.Request().Context(), id); err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, readCompleteResponse{
		EntryID:       strconv.FormatInt(id, 10),
		ReadCompleted: true,
		Read:          true,
	})
}

// MarkInterested 置/清「感兴趣」（true 同时标已读、清不感兴趣；false 仅撤销）。
// @Summary Toggle interested flag
// @Description Set/clear the interested flag; true also marks the entry read and clears not-interested; false only clears the flag.
// @Tags entries
// @Accept json
// @Produce json
// @Param id path int true "Entry ID"
// @Param request body notInterestedRequest true "Interested value"
// @Success 200 {object} interestedResponse
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /entries/{id}/interested [post]
func (h *EntryHandler) MarkInterested(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	var req notInterestedRequest
	if err := c.Bind(&req); err != nil || req.Value == nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "value is required"})
	}
	if err := h.service.MarkInterested(c.Request().Context(), id, *req.Value); err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, interestedResponse{
		EntryID:    strconv.FormatInt(id, 10),
		Interested: *req.Value,
	})
}

// MarkNotInterested 置/清「不感兴趣」（true 同时标已读、清感兴趣；false 仅撤销）。
// @Summary Toggle not-interested flag
// @Description Set/clear the not-interested flag; true also marks the entry read and clears interested; false only clears the flag.
// @Tags entries
// @Accept json
// @Produce json
// @Param id path int true "Entry ID"
// @Param request body notInterestedRequest true "Not-interested value"
// @Success 200 {object} notInterestedResponse
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /entries/{id}/not-interested [post]
func (h *EntryHandler) MarkNotInterested(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	var req notInterestedRequest
	if err := c.Bind(&req); err != nil || req.Value == nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "value is required"})
	}
	if err := h.service.MarkNotInterested(c.Request().Context(), id, *req.Value); err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, notInterestedResponse{
		EntryID:       strconv.FormatInt(id, 10),
		NotInterested: *req.Value,
	})
}

// MarkMoreLike 「多看这类」：true 置 more_like=1、已读，清感兴趣/不感兴趣；false 仅撤销 more_like。
// @Summary Toggle more-like flag
// @Description Set/clear the more-like flag; true marks the entry read and clears interested/not-interested; false only clears more-like.
// @Tags entries
// @Accept json
// @Produce json
// @Param id path int true "Entry ID"
// @Param request body moreLikeRequest true "More-like value"
// @Success 200 {object} moreLikeResponse
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /entries/{id}/more-like [post]
func (h *EntryHandler) MarkMoreLike(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	var req moreLikeRequest
	if err := c.Bind(&req); err != nil || req.Value == nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "value is required"})
	}
	moreLike, err := h.service.MarkMoreLike(c.Request().Context(), id, *req.Value)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, moreLikeResponse{
		EntryID:  strconv.FormatInt(id, 10),
		MoreLike: moreLike,
	})
}

// GetStarredCount returns the count of starred entries.
// @Summary Get starred count
// @Description Get the total count of starred entries
// @Tags entries
// @Produce json
// @Param contentType query string false "Only count this content type (article, picture, video, notification, social, podcast, allview); allview = no content-type filter (all content types)"
// @Success 200 {object} starredCountResponse
// @Failure 400 {object} errorResponse
// @Router /starred-count [get]
func (h *EntryHandler) GetStarredCount(c echo.Context) error {
	// contentType 可选：侧栏「只显示当前内容类型的星标」那一档要按类型数；
	// allview（前端新增一级「全部视图」）等同不传，按全部类型统计；非法值仍 400。
	contentType, ok := parseContentTypeFilter(c.QueryParam("contentType"))
	if !ok {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid contentType"})
	}
	rawContentType := ""
	if contentType != nil {
		rawContentType = *contentType
	}
	count, err := h.service.GetStarredCount(c.Request().Context(), rawContentType)
	if err != nil {
		logger.Error("entry starred count failed", "module", "handler", "action", "list", "resource", "entry", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}

	return c.JSON(http.StatusOK, starredCountResponse{Count: count})
}

// ViewMatchedFeeds returns the feeds currently matched by a saved view.
// @Summary List feeds matched by a saved view
// @Description Get the feeds currently matched by a saved view, with per-feed hit counts (dynamic; only count>0)
// @Tags entries
// @Produce json
// @Param id path int true "View ID"
// @Param contentType query string false "Only count this content type (article, picture, video, notification, social, podcast, allview); allview = no content-type filter (all content types)"
// @Success 200 {object} viewMatchedFeedsResponse
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /views/{id}/matched-feeds [get]
func (h *EntryHandler) ViewMatchedFeeds(c echo.Context) error {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}

	// allview（前端新增一级「全部视图」）等同不按内容类型过滤；非法值仍 400。
	contentType, ok := parseContentTypeFilter(c.QueryParam("contentType"))
	if !ok {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid contentType"})
	}

	feeds, err := h.service.ListViewMatchedFeeds(c.Request().Context(), id, contentType)
	if err != nil {
		logger.Error("entry list view matched feeds failed", "module", "handler", "action", "list", "resource", "entry", "result", "failed", "view_id", id, "error", err)
		return writeServiceError(c, err)
	}

	items := make([]viewMatchedFeedItem, len(feeds))
	for i, feed := range feeds {
		items[i] = viewMatchedFeedItem{
			FeedID:    strconv.FormatInt(feed.FeedID, 10),
			FeedTitle: feed.FeedTitle,
			Count:     feed.Count,
		}
	}
	return c.JSON(http.StatusOK, viewMatchedFeedsResponse{Feeds: items})
}

// ClearReadabilityCache clears all readable_content from entries.
// @Summary Clear readability cache
// @Description Delete all extracted readable content from entries
// @Tags entries
// @Produce json
// @Success 200 {object} entryClearResponse
// @Failure 500 {object} errorResponse
// @Router /entries/readability-cache [delete]
func (h *EntryHandler) ClearReadabilityCache(c echo.Context) error {
	deleted, err := h.service.ClearReadabilityCache(c.Request().Context())
	if err != nil {
		logger.Error("readability cache clear failed", "module", "handler", "action", "clear", "resource", "entry", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}

	logger.Info("readability cache cleared", "module", "handler", "action", "clear", "resource", "entry", "result", "ok", "count", deleted)
	return c.JSON(http.StatusOK, entryClearResponse{Deleted: deleted})
}

// ClearEntryCache deletes read and unstarred entries (preserves starred and unread entries).
// @Summary Clear entry cache
// @Description Delete read articles that are not starred (preserves starred and unread entries).
// @Tags entries
// @Produce json
// @Success 200 {object} entryClearResponse
// @Failure 500 {object} errorResponse
// @Router /entries/cache [delete]
func (h *EntryHandler) ClearEntryCache(c echo.Context) error {
	deleted, err := h.service.ClearEntryCache(c.Request().Context())
	if err != nil {
		logger.Error("entry cache clear failed", "module", "handler", "action", "clear", "resource", "entry", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}

	logger.Info("entry cache cleared", "module", "handler", "action", "clear", "resource", "entry", "result", "ok", "count", deleted)
	return c.JSON(http.StatusOK, entryClearResponse{Deleted: deleted})
}

func toEntryResponse(e model.Entry) entryResponse {
	resp := entryResponse{
		ID:              idToString(e.ID),
		FeedID:          idToString(e.FeedID),
		Title:           e.Title,
		URL:             e.URL,
		Content:         e.Content,
		ReadableContent: e.ReadableContent,
		ThumbnailURL:    e.ThumbnailURL,
		Author:          e.Author,
		Read:            e.Read,
		Starred:         e.Starred,
		Muted:           e.Muted,
		Folded:          e.Folded,
		Interested:      e.Interested,
		NotInterested:   e.NotInterested,
		ReadCompleted:   e.ReadCompleted,
		MoreLike:        e.MoreLike,
		OpenCount:       e.OpenCount,
		FilterID:        idPtrToString(e.FilterID),
		AutoTranslate:   e.AutoTranslate,
		AutoSummary:     e.AutoSummary,
		EnclosureURL:    e.EnclosureURL,
		EnclosureType:   e.EnclosureType,
		DurationSeconds: e.DurationSeconds,
		HasTranscript:   e.HasTranscript,
		CreatedAt:       e.CreatedAt.UTC().Format(time.RFC3339),
		UpdatedAt:       e.UpdatedAt.UTC().Format(time.RFC3339),
	}

	if e.PublishedAt != nil {
		formatted := e.PublishedAt.UTC().Format(time.RFC3339)
		resp.PublishedAt = &formatted
	}
	if e.OpenedAt != nil {
		opened := e.OpenedAt.UTC().Format(time.RFC3339)
		resp.OpenedAt = &opened
	}

	return resp
}

type podcastProgressItem struct {
	EntryID   string  `json:"entryId"`
	Position  float64 `json:"position"`
	Duration  float64 `json:"duration"`
	UpdatedAt string  `json:"updatedAt"`
}

type podcastProgressResponse struct {
	Progress map[string]podcastProgressItem `json:"progress"`
}

type savePodcastProgressRequest struct {
	Position float64 `json:"position"`
	Duration float64 `json:"duration"`
}

// ListPodcastProgress godoc
// @Summary List podcast playback progress
// @Description Get playback progress for all podcast episodes (seconds)
// @Tags entries
// @Produce json
// @Success 200 {object} podcastProgressResponse
// @Failure 500 {object} errorResponse
// @Router /podcast/progress [get]
func (h *EntryHandler) ListPodcastProgress(c echo.Context) error {
	items, err := h.service.ListPodcastProgress(c.Request().Context())
	if err != nil {
		logger.Error("podcast progress list failed", "module", "handler", "action", "list", "resource", "podcast", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}
	resp := podcastProgressResponse{Progress: make(map[string]podcastProgressItem, len(items))}
	for _, item := range items {
		id := idToString(item.EntryID)
		resp.Progress[id] = podcastProgressItem{
			EntryID:   id,
			Position:  item.Position,
			Duration:  item.Duration,
			UpdatedAt: item.UpdatedAt.UTC().Format(time.RFC3339),
		}
	}
	return c.JSON(http.StatusOK, resp)
}

// SavePodcastProgress godoc
// @Summary Save podcast playback progress
// @Description Upsert playback progress for a podcast episode (seconds)
// @Tags entries
// @Accept json
// @Produce json
// @Param entryId path int true "Entry ID"
// @Param body body savePodcastProgressRequest true "Playback position and duration"
// @Success 204 "No Content"
// @Failure 400 {object} errorResponse
// @Router /podcast/progress/{entryId} [put]
func (h *EntryHandler) SavePodcastProgress(c echo.Context) error {
	entryID, err := parseIDParam(c, "entryId")
	if err != nil || entryID <= 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entryId"})
	}
	var req savePodcastProgressRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	if err := h.service.SavePodcastProgress(c.Request().Context(), entryID, req.Position, req.Duration); err != nil {
		if errors.Is(err, service.ErrInvalid) {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid progress"})
		}
		logger.Error("podcast progress save failed", "module", "handler", "action", "update", "resource", "podcast", "result", "failed", "entry_id", entryID, "error", err)
		return writeServiceError(c, err)
	}
	return c.NoContent(http.StatusNoContent)
}
