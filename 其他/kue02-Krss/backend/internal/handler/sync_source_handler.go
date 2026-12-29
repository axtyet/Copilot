package handler

import (
	"context"
	"net/http"
	"strings"
	"time"

	"github.com/labstack/echo/v4"

	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

// SyncSourceHandler 同步源（sync.source）状态与手动触发。
// 契约见 docs/plugins/sync-source.md：字段名是前端契约，不可改。
type SyncSourceHandler struct {
	service service.SyncSourceService
}

// NewSyncSourceHandler 构造同步源 handler。
func NewSyncSourceHandler(svc service.SyncSourceService) *SyncSourceHandler {
	return &SyncSourceHandler{service: svc}
}

// RegisterRoutes 注册同步源路由（挂在已鉴权的 /api 组下）。
func (h *SyncSourceHandler) RegisterRoutes(g *echo.Group) {
	g.GET("/sync-source/status", h.Status)
	g.POST("/sync-source/sync", h.Sync)
	// 轻量订阅元数据同步（按需）：只刷新分类/订阅清单与规则字段，不拉条目/不推进游标。
	g.POST("/sync-source/sync-feeds", h.SyncFeeds)
	g.GET("/sync-source/add-policy", h.AddPolicy)
	// 宿主原生转换能力：单条 / 按同步源插件批量 / 各插件托管数量统计。
	g.GET("/sync-source/managed-counts", h.ManagedCounts)
	g.POST("/sync-source/feeds/:id/convert-to-local", h.ConvertFeedToLocal)
	g.POST("/sync-source/plugins/:pluginId/convert-all-to-local", h.ConvertAllFeedsToLocal)
}

type syncSourceSyncResponse struct {
	Started bool `json:"started"`
}

// syncSourceFeedsResponse POST /api/sync-source/sync-feeds 的响应：
// Synced=true 表示本次请求完成（或加入完成）了一次轻量元数据同步；
// false 时 Reason 为 busy / cooldown / in_progress / unsupported / error（不阻塞调用方）。
type syncSourceFeedsResponse struct {
	Synced          bool   `json:"synced"`
	LastFeedsSyncAt string `json:"lastFeedsSyncAt"`
	Reason          string `json:"reason,omitempty"`
}

type syncSourceManagedCountsResponse struct {
	Counts map[string]int `json:"counts"`
}

type syncSourceConvertAllResponse struct {
	PluginID  string   `json:"pluginId"`
	Converted int      `json:"converted"`
	FeedIDs   []string `json:"feedIds"`
}

// Status godoc
// @Summary 同步源状态（当前选中插件、启用/授权、同步中、最近同步时间与错误、待回写变更数）
// @Tags sync-source
// @Produce json
// @Success 200 {object} service.SyncSourceStatus
// @Router /api/sync-source/status [get]
func (h *SyncSourceHandler) Status(c echo.Context) error {
	status, err := h.service.Status(c.Request().Context())
	if err != nil {
		logger.Error("sync source status failed", "module", "handler", "action", "get", "resource", "sync_source", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, status)
}

// AddPolicy godoc
// @Summary 新增订阅路由策略（当前是否把新增订阅先交给同步源插件创建；active=false 即走本地 RSS/MCP）
// @Tags sync-source
// @Produce json
// @Success 200 {object} service.SyncSourceAddPolicy
// @Failure 409 {object} errorResponse "多个同步源插件同时开启自动新增订阅"
// @Router /api/sync-source/add-policy [get]
func (h *SyncSourceHandler) AddPolicy(c echo.Context) error {
	policy, err := h.service.AddPolicy(c.Request().Context())
	if err != nil {
		logger.Error("sync source add policy failed", "module", "handler", "action", "get", "resource", "sync_source", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, policy)
}

// Sync godoc
// @Summary 立即同步（异步触发一轮同步源拉取；已在跑时 started=false）
// @Tags sync-source
// @Produce json
// @Success 200 {object} syncSourceSyncResponse
// @Failure 400 {object} errorResponse "未配置同步源"
// @Failure 409 {object} errorResponse "同步源插件未启用 / 未授权 sync.source / 未注册 sync.source 能力"
// @Router /api/sync-source/sync [post]
func (h *SyncSourceHandler) Sync(c echo.Context) error {
	started, err := h.service.TriggerSync(c.Request().Context())
	if err != nil {
		logger.Warn("sync source trigger failed", "module", "handler", "action", "sync", "resource", "sync_source", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, syncSourceSyncResponse{Started: started})
}

// SyncFeeds godoc
// @Summary 按需轻量同步订阅元数据（只拉分类+订阅清单与规则字段；不拉条目、不推进游标、不推 outbox）
// @Description 立即触发一次 op=feeds 轻量元数据同步并短等待完成（服务端上限约 8 秒）。已有整轮同步/转换/outbox 在跑、
// @Description 刚同步过处于短 cooldown、或插件未声明 sync.metadataSync 时直接返回 synced=false 与 reason，不阻塞。
// @Tags sync-source
// @Produce json
// @Success 200 {object} syncSourceFeedsResponse
// @Failure 400 {object} errorResponse "未配置同步源"
// @Failure 409 {object} errorResponse "同步源插件未启用 / 未获授权 sync.source / 未注册 sync.source 能力"
// @Router /api/sync-source/sync-feeds [post]
func (h *SyncSourceHandler) SyncFeeds(c echo.Context) error {
	ctx, cancel := context.WithTimeout(c.Request().Context(), 8*time.Second)
	defer cancel()
	result, err := h.service.SyncFeedsNow(ctx)
	if err != nil {
		logger.Warn("sync source metadata sync failed", "module", "handler", "action", "sync_feeds", "resource", "sync_source", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, syncSourceFeedsResponse{
		Synced:          result.Synced,
		LastFeedsSyncAt: result.LastFeedsSyncAt,
		Reason:          result.Reason,
	})
}

// ManagedCounts godoc
// @Summary 各同步源插件当前托管的订阅数量（如 {"sync-source-a": 68}）
// @Tags sync-source
// @Produce json
// @Success 200 {object} syncSourceManagedCountsResponse
// @Router /api/sync-source/managed-counts [get]
func (h *SyncSourceHandler) ManagedCounts(c echo.Context) error {
	counts, err := h.service.ManagedFeedCounts(c.Request().Context())
	if err != nil {
		logger.Error("sync source managed counts failed", "module", "handler", "action", "get", "resource", "sync_source", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}
	if counts == nil {
		counts = map[string]int{}
	}
	return c.JSON(http.StatusOK, syncSourceManagedCountsResponse{Counts: counts})
}

// ConvertFeedToLocal godoc
// @Summary 将一条同步源托管订阅转换为本地 RSS（宿主原生单条转换；仅本地事务，不访问/不取消远端订阅）
// @Tags sync-source
// @Produce json
// @Param id path int true "Feed ID"
// @Success 200 {object} feedResponse
// @Failure 400 {object} errorResponse "非法订阅 ID"
// @Failure 404 {object} errorResponse "订阅不存在"
// @Failure 409 {object} errorResponse "订阅当前不由同步源托管"
// @Router /api/sync-source/feeds/{id}/convert-to-local [post]
func (h *SyncSourceHandler) ConvertFeedToLocal(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	feed, err := h.service.ConvertFeedToLocal(c.Request().Context(), id)
	if err != nil {
		logger.Warn("sync source convert feed to local failed", "module", "handler", "action", "convert", "resource", "feed", "feed_id", id, "result", "failed", "error", err)
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, toFeedResponse(feed))
}

// ConvertAllFeedsToLocal godoc
// @Summary 把某个同步源插件托管的全部订阅一次事务转换为本地 RSS（宿主原生批量转换；仅本地事务，不访问/不取消远端订阅）
// @Description 成功后异步触发一次范围本地刷新（复用刷新服务的并发上限与同主机限流）。重复调用幂等：已转换后返回 converted=0。
// @Tags sync-source
// @Produce json
// @Param pluginId path string true "同步源插件 ID"
// @Success 200 {object} syncSourceConvertAllResponse
// @Failure 400 {object} errorResponse "非法插件 ID"
// @Router /api/sync-source/plugins/{pluginId}/convert-all-to-local [post]
func (h *SyncSourceHandler) ConvertAllFeedsToLocal(c echo.Context) error {
	pluginID := strings.TrimSpace(c.Param("pluginId"))
	if pluginID == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	result, err := h.service.ConvertAllManagedFeedsToLocal(c.Request().Context(), pluginID)
	if err != nil {
		logger.Warn("sync source convert all feeds to local failed", "module", "handler", "action", "convert_all", "resource", "sync_source", "plugin_id", pluginID, "result", "failed", "error", err)
		return writeServiceError(c, err)
	}
	feedIDs := make([]string, 0, len(result.FeedIDs))
	for _, id := range result.FeedIDs {
		feedIDs = append(feedIDs, idToString(id))
	}
	if feedIDs == nil {
		feedIDs = []string{}
	}
	return c.JSON(http.StatusOK, syncSourceConvertAllResponse{
		PluginID:  result.PluginID,
		Converted: result.Converted,
		FeedIDs:   feedIDs,
	})
}
