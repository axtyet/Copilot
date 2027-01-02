package handler

import (
	"context"
	"errors"
	"net/http"
	"strconv"
	"strings"

	"github.com/kue02/krss/sdk/plugin"
	"github.com/labstack/echo/v4"
	"krss/backend/internal/service"
)

// 通用宿主只读数据 API handler（插件 token 域）：
//
//	GET /api/plugins/:id/host/feeds
//	GET /api/plugins/:id/host/folders
//	GET /api/plugins/:id/host/filters
//	GET /api/plugins/:id/host/entries?view=...|folderId=...|filterId=...|feedIds=1,2|all=true|entryIds=1,2&limit=50
//	GET /api/plugins/:id/host/stats
//	GET /api/plugins/:id/host/entry-ids?unread=true|false&starred=true
//
// 权限校验（启用 + 对应 permission 已授予）在 service 层完成；这里只解析请求与映射错误状态。

type pluginHostDataService interface {
	PluginHostFeeds(ctx context.Context, pluginID string) ([]plugin.HostFeed, error)
	PluginHostFolders(ctx context.Context, pluginID string) ([]plugin.HostFolder, error)
	PluginHostFilters(ctx context.Context, pluginID string) ([]plugin.HostFilter, error)
	PluginHostEntries(ctx context.Context, pluginID string, q plugin.HostEntriesQuery) (plugin.HostEntriesResponse, error)
	PluginHostStats(ctx context.Context, pluginID string) (plugin.HostStats, error)
	PluginHostEntryIDs(ctx context.Context, pluginID string, q plugin.HostEntryIDsQuery) ([]string, error)
	PluginHostSemanticSearch(ctx context.Context, pluginID string, q plugin.HostSemanticSearchQuery) (plugin.HostSemanticSearchResponse, error)
	PluginHostSimilar(ctx context.Context, pluginID string, q plugin.HostSimilarQuery) (plugin.HostSimilarResponse, error)
	PluginHostEmbeddingStatus(ctx context.Context, pluginID string) (plugin.HostEmbeddingStatus, error)
	PluginHostTags(ctx context.Context, pluginID string, includeCandidates bool) ([]plugin.HostTag, error)
	PluginHostEntryTags(ctx context.Context, pluginID, entryID string) ([]plugin.HostEntryTag, error)
	PluginHostRecommendPreferences(ctx context.Context, pluginID string) (plugin.HostRecommendPreferences, error)
}

func (h *PluginHandler) hostDataService(c echo.Context) (pluginHostDataService, bool) {
	svc, ok := h.service.(pluginHostDataService)
	if !ok {
		_ = c.JSON(http.StatusNotImplemented, errorResponse{Error: "当前部署未接宿主只读数据 API"})
	}
	return svc, ok
}

func (h *PluginHandler) writeHostDataError(c echo.Context, err error) error {
	switch {
	case errors.Is(err, service.ErrPluginNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginDisabled):
		// 插件停用：与未授权同样按 403 明确拒绝，不静默返回空数据。
		return c.JSON(http.StatusForbidden, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginCapabilityNotGranted):
		return c.JSON(http.StatusForbidden, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: "目标不存在"})
	case errors.Is(err, service.ErrInvalid):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginHostDataRecommendUnavailable):
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "推荐服务暂不可用"})
	case errors.Is(err, service.ErrPluginHostDataSemanticUnavailable):
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginHostDataUnavailable):
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "宿主只读数据 API 不可用"})
	default:
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "读取宿主数据失败"})
	}
}

// PluginHostFeeds 列出订阅展示字段（feeds:read）。
func (h *PluginHandler) PluginHostFeeds(c echo.Context) error {
	svc, ok := h.hostDataService(c)
	if !ok {
		return nil
	}
	feeds, err := svc.PluginHostFeeds(c.Request().Context(), strings.TrimSpace(c.Param("id")))
	if err != nil {
		return h.writeHostDataError(c, err)
	}
	if feeds == nil {
		feeds = []plugin.HostFeed{}
	}
	return c.JSON(http.StatusOK, plugin.HostFeedsResponse{Feeds: feeds})
}

// PluginHostFolders 列出文件夹（feeds:read）。
func (h *PluginHandler) PluginHostFolders(c echo.Context) error {
	svc, ok := h.hostDataService(c)
	if !ok {
		return nil
	}
	folders, err := svc.PluginHostFolders(c.Request().Context(), strings.TrimSpace(c.Param("id")))
	if err != nil {
		return h.writeHostDataError(c, err)
	}
	if folders == nil {
		folders = []plugin.HostFolder{}
	}
	return c.JSON(http.StatusOK, plugin.HostFoldersResponse{Folders: folders})
}

// PluginHostFilters 列出过滤规则 / 智能文件夹（filters:read）。
func (h *PluginHandler) PluginHostFilters(c echo.Context) error {
	svc, ok := h.hostDataService(c)
	if !ok {
		return nil
	}
	filters, err := svc.PluginHostFilters(c.Request().Context(), strings.TrimSpace(c.Param("id")))
	if err != nil {
		return h.writeHostDataError(c, err)
	}
	if filters == nil {
		filters = []plugin.HostFilter{}
	}
	return c.JSON(http.StatusOK, plugin.HostFiltersResponse{Filters: filters})
}

// PluginHostEntries 按目标查询条目（entries:read；content 需 entries:full）。
func (h *PluginHandler) PluginHostEntries(c echo.Context) error {
	svc, ok := h.hostDataService(c)
	if !ok {
		return nil
	}
	query := c.QueryParams()
	q := plugin.HostEntriesQuery{
		View:        strings.TrimSpace(query.Get("view")),
		FolderID:    strings.TrimSpace(query.Get("folderId")),
		FilterID:    strings.TrimSpace(query.Get("filterId")),
		FeedIDs:     parseHostFeedIDsQuery(query["feedIds"]),
		EntryIDs:    parseHostFeedIDsQuery(query["entryIds"]),
		BeforeID:    strings.TrimSpace(query.Get("beforeId")),
		AfterID:     strings.TrimSpace(query.Get("afterId")),
		Sort:        strings.TrimSpace(query.Get("sort")),
		StarredOnly: strings.TrimSpace(query.Get("starred")) == "true",
		Keyword:     strings.TrimSpace(query.Get("q")),
		Before:      strings.TrimSpace(query.Get("before")),
		After:       strings.TrimSpace(query.Get("after")),
	}
	if rawUnread := strings.TrimSpace(query.Get("unread")); rawUnread != "" {
		unread, err := strconv.ParseBool(rawUnread)
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "unread 非法"})
		}
		q.UnreadOnly = &unread
	}
	if rawStarred := strings.TrimSpace(query.Get("starred")); rawStarred != "" && rawStarred != "true" && rawStarred != "false" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "starred 非法"})
	}
	if rawAll := strings.TrimSpace(query.Get("all")); rawAll != "" {
		all, err := strconv.ParseBool(rawAll)
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "all 非法"})
		}
		q.All = all
	}
	if rawFull := strings.TrimSpace(query.Get("fullContent")); rawFull != "" {
		full, err := strconv.ParseBool(rawFull)
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "fullContent 非法"})
		}
		q.FullContent = full
	}
	if rawOffset := strings.TrimSpace(query.Get("offset")); rawOffset != "" {
		offset, err := strconv.Atoi(rawOffset)
		if err != nil || offset < 0 {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "offset 非法"})
		}
		q.Offset = offset
	}
	if rawLimit := strings.TrimSpace(query.Get("limit")); rawLimit != "" {
		limit, err := strconv.Atoi(rawLimit)
		if err != nil || limit <= 0 {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "limit 非法"})
		}
		q.Limit = limit
	}
	resp, err := svc.PluginHostEntries(c.Request().Context(), strings.TrimSpace(c.Param("id")), q)
	if err != nil {
		return h.writeHostDataError(c, err)
	}
	if resp.Entries == nil {
		resp.Entries = []plugin.HostEntry{}
	}
	return c.JSON(http.StatusOK, resp)
}

// PluginHostStats 返回未读 / 星标统计（entries:read）。
func (h *PluginHandler) PluginHostStats(c echo.Context) error {
	svc, ok := h.hostDataService(c)
	if !ok {
		return nil
	}
	stats, err := svc.PluginHostStats(c.Request().Context(), strings.TrimSpace(c.Param("id")))
	if err != nil {
		return h.writeHostDataError(c, err)
	}
	if stats.FeedUnread == nil {
		stats.FeedUnread = map[string]int{}
	}
	if stats.FolderUnread == nil {
		stats.FolderUnread = map[string]int{}
	}
	return c.JSON(http.StatusOK, stats)
}

// PluginHostEntryIDs 按已读 / 星标状态取条目 ID 列表（entries:read，按条目 ID 升序）。
func (h *PluginHandler) PluginHostEntryIDs(c echo.Context) error {
	svc, ok := h.hostDataService(c)
	if !ok {
		return nil
	}
	query := c.QueryParams()
	q := plugin.HostEntryIDsQuery{StarredOnly: strings.TrimSpace(query.Get("starred")) == "true"}
	if rawStarred := strings.TrimSpace(query.Get("starred")); rawStarred != "" && rawStarred != "true" && rawStarred != "false" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "starred 非法"})
	}
	if rawUnread := strings.TrimSpace(query.Get("unread")); rawUnread != "" {
		unread, err := strconv.ParseBool(rawUnread)
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "unread 非法"})
		}
		q.UnreadOnly = &unread
	}
	ids, err := svc.PluginHostEntryIDs(c.Request().Context(), strings.TrimSpace(c.Param("id")), q)
	if err != nil {
		return h.writeHostDataError(c, err)
	}
	if ids == nil {
		ids = []string{}
	}
	return c.JSON(http.StatusOK, map[string]any{"ids": ids})
}

// parseHostFeedIDsQuery 兼容 feedIds=1,2 与重复参数 feedIds=1&feedIds=2 两种写法；保留空项交给 service 报错。
func parseHostFeedIDsQuery(raw []string) []string {
	out := make([]string, 0, len(raw))
	for _, item := range raw {
		for _, part := range strings.Split(item, ",") {
			if part = strings.TrimSpace(part); part != "" {
				out = append(out, part)
			}
		}
	}
	return out
}

// PluginHostSemanticSearch 语义搜索宿主条目（entries:read）；不可用时回退关键词并在响应里标 fallback。
//
//	GET /api/plugins/:id/host/semantic-search?q=...&limit=20&offset=0&feedId=...&unreadOnly=true&starredOnly=true
func (h *PluginHandler) PluginHostSemanticSearch(c echo.Context) error {
	svc, ok := h.hostDataService(c)
	if !ok {
		return nil
	}
	query := c.QueryParams()
	q := plugin.HostSemanticSearchQuery{
		Query:       strings.TrimSpace(query.Get("q")),
		FeedID:      strings.TrimSpace(query.Get("feedId")),
		UnreadOnly:  strings.EqualFold(query.Get("unreadOnly"), "true") || query.Get("unreadOnly") == "1",
		StarredOnly: strings.EqualFold(query.Get("starredOnly"), "true") || query.Get("starredOnly") == "1",
	}
	if raw := strings.TrimSpace(query.Get("offset")); raw != "" {
		offset, err := strconv.Atoi(raw)
		if err != nil || offset < 0 {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "offset 非法"})
		}
		q.Offset = offset
	}
	if raw := strings.TrimSpace(query.Get("limit")); raw != "" {
		limit, err := strconv.Atoi(raw)
		if err != nil || limit <= 0 {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "limit 非法"})
		}
		q.Limit = limit
	}
	resp, err := svc.PluginHostSemanticSearch(c.Request().Context(), strings.TrimSpace(c.Param("id")), q)
	if err != nil {
		return h.writeHostDataError(c, err)
	}
	if resp.Hits == nil {
		resp.Hits = []plugin.HostSemanticHit{}
	}
	return c.JSON(http.StatusOK, resp)
}

// PluginHostEmbeddingStatus 语义检索索引状态（entries:read；只读）。
//
//	GET /api/plugins/:id/host/embedding-status
func (h *PluginHandler) PluginHostEmbeddingStatus(c echo.Context) error {
	svc, ok := h.hostDataService(c)
	if !ok {
		return nil
	}
	resp, err := svc.PluginHostEmbeddingStatus(c.Request().Context(), strings.TrimSpace(c.Param("id")))
	if err != nil {
		return h.writeHostDataError(c, err)
	}
	return c.JSON(http.StatusOK, resp)
}

// PluginHostSimilar 找与某条相似的条目（entries:read）。
//
//	GET /api/plugins/:id/host/entries/:entryId/similar?limit=10
func (h *PluginHandler) PluginHostSimilar(c echo.Context) error {
	svc, ok := h.hostDataService(c)
	if !ok {
		return nil
	}
	q := plugin.HostSimilarQuery{
		EntryID: strings.TrimSpace(c.Param("entryId")),
	}
	if raw := strings.TrimSpace(c.QueryParam("limit")); raw != "" {
		limit, err := strconv.Atoi(raw)
		if err != nil || limit <= 0 {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "limit 非法"})
		}
		q.Limit = limit
	}
	resp, err := svc.PluginHostSimilar(c.Request().Context(), strings.TrimSpace(c.Param("id")), q)
	if err != nil {
		return h.writeHostDataError(c, err)
	}
	if resp.Hits == nil {
		resp.Hits = []plugin.HostSemanticHit{}
	}
	return c.JSON(http.StatusOK, resp)
}

// PluginHostTags 列出 Jev 受控标签库（entries:read）。
//
//	GET /api/plugins/:id/host/tags?includeCandidates=true
func (h *PluginHandler) PluginHostTags(c echo.Context) error {
	svc, ok := h.hostDataService(c)
	if !ok {
		return nil
	}
	include := strings.EqualFold(c.QueryParam("includeCandidates"), "true") || c.QueryParam("includeCandidates") == "1"
	tags, err := svc.PluginHostTags(c.Request().Context(), strings.TrimSpace(c.Param("id")), include)
	if err != nil {
		return h.writeHostDataError(c, err)
	}
	if tags == nil {
		tags = []plugin.HostTag{}
	}
	return c.JSON(http.StatusOK, map[string]any{"tags": tags})
}

// PluginHostEntryTags 读取条目标签（entries:read）。
//
//	GET /api/plugins/:id/host/entries/:entryId/tags
func (h *PluginHandler) PluginHostEntryTags(c echo.Context) error {
	svc, ok := h.hostDataService(c)
	if !ok {
		return nil
	}
	tags, err := svc.PluginHostEntryTags(c.Request().Context(), strings.TrimSpace(c.Param("id")), strings.TrimSpace(c.Param("entryId")))
	if err != nil {
		return h.writeHostDataError(c, err)
	}
	if tags == nil {
		tags = []plugin.HostEntryTag{}
	}
	return c.JSON(http.StatusOK, map[string]any{"tags": tags})
}

// PluginHostRecommendPreferences 读取推荐设置快照（entries:read；只读）。
//
//	GET /api/plugins/:id/host/recommend-preferences
func (h *PluginHandler) PluginHostRecommendPreferences(c echo.Context) error {
	svc, ok := h.hostDataService(c)
	if !ok {
		return nil
	}
	prefs, err := svc.PluginHostRecommendPreferences(c.Request().Context(), strings.TrimSpace(c.Param("id")))
	if err != nil {
		return h.writeHostDataError(c, err)
	}
	return c.JSON(http.StatusOK, prefs)
}
