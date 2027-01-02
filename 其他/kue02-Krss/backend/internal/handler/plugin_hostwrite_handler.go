package handler

import (
	"context"
	"errors"
	"net/http"
	"strings"

	"github.com/kue02/krss/sdk/plugin"
	"github.com/labstack/echo/v4"
	"krss/backend/internal/service"
)

// 通用宿主写 API handler（插件 token 域）：
//
//	POST   /api/plugins/:id/host/entries/:entryId/read
//	POST   /api/plugins/:id/host/entries/:entryId/starred
//	POST   /api/plugins/:id/host/entries/state
//	POST   /api/plugins/:id/host/entries/mark-all-read
//	POST   /api/plugins/:id/host/feeds
//	PUT    /api/plugins/:id/host/feeds/:feedId
//	POST   /api/plugins/:id/host/feeds/:feedId/move
//	DELETE /api/plugins/:id/host/feeds/:feedId
//	POST   /api/plugins/:id/host/folders
//	PUT    /api/plugins/:id/host/folders/:folderId
//	POST   /api/plugins/:id/host/folders/:folderId/move
//	DELETE /api/plugins/:id/host/folders/:folderId
//	POST   /api/plugins/:id/host/filters
//	PUT    /api/plugins/:id/host/filters/:filterId
//	POST   /api/plugins/:id/host/filters/:filterId/toggle
//	DELETE /api/plugins/:id/host/filters/:filterId?revert=
//	GET    /api/plugins/:id/host/credentials?site=
//	PUT    /api/plugins/:id/host/credentials?site=
//
// 权限门禁（存在 + 已启用 + 对应权限已授予）在 service 层完成；这里只解析请求与映射错误状态。

type pluginHostWriteService interface {
	PluginHostEntrySetRead(ctx context.Context, pluginID, entryID string, read bool) error
	PluginHostEntrySetStarred(ctx context.Context, pluginID, entryID string, starred bool) error
	PluginHostUpdateEntriesState(ctx context.Context, pluginID string, in plugin.HostEntryStateUpdate) (plugin.HostEntryStateResult, error)
	PluginHostMarkAllRead(ctx context.Context, pluginID string, in plugin.HostMarkAllReadRequest) error
	PluginHostRecordImpressions(ctx context.Context, pluginID string, entryIDs []string) (int, error)
	PluginHostRecordDwell(ctx context.Context, pluginID, entryID string, dwellMs int64) error

	PluginHostCreateFeed(ctx context.Context, pluginID string, in plugin.HostFeedInput) (plugin.HostFeed, error)
	PluginHostUpdateFeed(ctx context.Context, pluginID, id string, in plugin.HostFeedUpdate) error
	PluginHostMoveFeed(ctx context.Context, pluginID, id, folderID string) error
	PluginHostDeleteFeed(ctx context.Context, pluginID, id string) error

	PluginHostCreateFolder(ctx context.Context, pluginID string, in plugin.HostFolderInput) (plugin.HostFolder, error)
	PluginHostUpdateFolder(ctx context.Context, pluginID, id string, in plugin.HostFolderUpdate) error
	PluginHostMoveFolder(ctx context.Context, pluginID, id, parentID string) error
	PluginHostDeleteFolder(ctx context.Context, pluginID, id string) error

	PluginHostCreateFilter(ctx context.Context, pluginID string, in plugin.HostFilterInput) (plugin.HostFilter, error)
	PluginHostUpdateFilter(ctx context.Context, pluginID, id string, in plugin.HostFilterInput) error
	PluginHostToggleFilter(ctx context.Context, pluginID, id string, enabled bool) error
	PluginHostDeleteFilter(ctx context.Context, pluginID, id string, revert bool) error

	PluginHostCredentials(ctx context.Context, pluginID, site string) (map[string]string, error)
	PluginHostCredentialsForAccount(ctx context.Context, pluginID, site, accountID string) (map[string]string, error)
	PluginHostCredentialAccounts(ctx context.Context, pluginID, site string) ([]plugin.HostCredentialAccount, error)
	PluginHostRSSHub(ctx context.Context, pluginID string) (plugin.RSSHubConfig, error)
	PluginHostSaveCredentials(ctx context.Context, pluginID, site string, values map[string]string) error
}

func (h *PluginHandler) hostWriteService(c echo.Context) (pluginHostWriteService, bool) {
	svc, ok := h.service.(pluginHostWriteService)
	if !ok {
		_ = c.JSON(http.StatusNotImplemented, errorResponse{Error: "当前部署未接宿主写 API"})
	}
	return svc, ok
}

func (h *PluginHandler) writeHostWriteError(c echo.Context, err error) error {
	switch {
	case errors.Is(err, service.ErrPluginNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginDisabled):
		return c.JSON(http.StatusForbidden, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginCapabilityNotGranted),
		errors.Is(err, service.ErrPluginCredentialSiteUndeclared),
		errors.Is(err, service.ErrPluginCredentialPermissionUndeclared):
		return c.JSON(http.StatusForbidden, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: "目标不存在"})
	case errors.Is(err, service.ErrInvalid):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginHostWriteUnavailable):
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "宿主写 API 不可用"})
	default:
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "写入宿主数据失败"})
	}
}

type hostEntryStateRequest struct {
	Read    *bool `json:"read"`
	Starred *bool `json:"starred"`
}

type hostMoveRequest struct {
	FolderID string `json:"folderId"`
	ParentID string `json:"parentId"`
}

type hostFilterToggleRequest struct {
	Enabled bool `json:"enabled"`
}

type hostCredentialsRequest struct {
	Values map[string]string `json:"values"`
}

// ---------------------------------------------------------------------------
// 条目状态
// ---------------------------------------------------------------------------

// PluginHostEntryMarkRead 标记条目已读 / 未读。
func (h *PluginHandler) PluginHostEntryMarkRead(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	var req hostEntryStateRequest
	if err := c.Bind(&req); err != nil || req.Read == nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "read 非法"})
	}
	err := svc.PluginHostEntrySetRead(c.Request().Context(), strings.TrimSpace(c.Param("id")),
		strings.TrimSpace(c.Param("entryId")), *req.Read)
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"status": http.StatusOK})
}

// PluginHostEntryMarkStarred 标记条目星标 / 取消星标。
func (h *PluginHandler) PluginHostEntryMarkStarred(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	var req hostEntryStateRequest
	if err := c.Bind(&req); err != nil || req.Starred == nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "starred 非法"})
	}
	err := svc.PluginHostEntrySetStarred(c.Request().Context(), strings.TrimSpace(c.Param("id")),
		strings.TrimSpace(c.Param("entryId")), *req.Starred)
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"status": http.StatusOK})
}

// PluginHostEntryBulkState 批量修改条目已读 / 星标状态。
func (h *PluginHandler) PluginHostEntryBulkState(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	var req plugin.HostEntryStateUpdate
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "参数非法"})
	}
	res, err := svc.PluginHostUpdateEntriesState(c.Request().Context(), strings.TrimSpace(c.Param("id")), req)
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, res)
}

// PluginHostEntryMarkAllRead 按范围把未读标为已读。
func (h *PluginHandler) PluginHostEntryMarkAllRead(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	var req plugin.HostMarkAllReadRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "参数非法"})
	}
	if err := svc.PluginHostMarkAllRead(c.Request().Context(), strings.TrimSpace(c.Param("id")), req); err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"status": http.StatusOK})
}

// ---------------------------------------------------------------------------
// 订阅
// ---------------------------------------------------------------------------

// PluginHostCreateFeed 新建订阅。
func (h *PluginHandler) PluginHostCreateFeed(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	var in plugin.HostFeedInput
	if err := c.Bind(&in); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	feed, err := svc.PluginHostCreateFeed(c.Request().Context(), strings.TrimSpace(c.Param("id")), in)
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, feed)
}

// PluginHostUpdateFeed 修改订阅。
func (h *PluginHandler) PluginHostUpdateFeed(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	var in plugin.HostFeedUpdate
	if err := c.Bind(&in); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	err := svc.PluginHostUpdateFeed(c.Request().Context(), strings.TrimSpace(c.Param("id")),
		strings.TrimSpace(c.Param("feedId")), in)
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"status": http.StatusOK})
}

// PluginHostMoveFeed 移动订阅到指定文件夹。
func (h *PluginHandler) PluginHostMoveFeed(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	var req hostMoveRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	err := svc.PluginHostMoveFeed(c.Request().Context(), strings.TrimSpace(c.Param("id")),
		strings.TrimSpace(c.Param("feedId")), req.FolderID)
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"status": http.StatusOK})
}

// PluginHostDeleteFeed 删除订阅。
func (h *PluginHandler) PluginHostDeleteFeed(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	err := svc.PluginHostDeleteFeed(c.Request().Context(), strings.TrimSpace(c.Param("id")),
		strings.TrimSpace(c.Param("feedId")))
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"status": http.StatusOK})
}

// ---------------------------------------------------------------------------
// 文件夹
// ---------------------------------------------------------------------------

// PluginHostCreateFolder 新建文件夹。
func (h *PluginHandler) PluginHostCreateFolder(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	var in plugin.HostFolderInput
	if err := c.Bind(&in); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	folder, err := svc.PluginHostCreateFolder(c.Request().Context(), strings.TrimSpace(c.Param("id")), in)
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, folder)
}

// PluginHostUpdateFolder 修改文件夹。
func (h *PluginHandler) PluginHostUpdateFolder(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	var in plugin.HostFolderUpdate
	if err := c.Bind(&in); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	err := svc.PluginHostUpdateFolder(c.Request().Context(), strings.TrimSpace(c.Param("id")),
		strings.TrimSpace(c.Param("folderId")), in)
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"status": http.StatusOK})
}

// PluginHostMoveFolder 移动文件夹。
func (h *PluginHandler) PluginHostMoveFolder(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	var req hostMoveRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	err := svc.PluginHostMoveFolder(c.Request().Context(), strings.TrimSpace(c.Param("id")),
		strings.TrimSpace(c.Param("folderId")), req.ParentID)
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"status": http.StatusOK})
}

// PluginHostDeleteFolder 删除文件夹。
func (h *PluginHandler) PluginHostDeleteFolder(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	err := svc.PluginHostDeleteFolder(c.Request().Context(), strings.TrimSpace(c.Param("id")),
		strings.TrimSpace(c.Param("folderId")))
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"status": http.StatusOK})
}

// ---------------------------------------------------------------------------
// 过滤规则
// ---------------------------------------------------------------------------

// PluginHostCreateFilter 新建规则 / 智能视图。
func (h *PluginHandler) PluginHostCreateFilter(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	var in plugin.HostFilterInput
	if err := c.Bind(&in); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	filter, err := svc.PluginHostCreateFilter(c.Request().Context(), strings.TrimSpace(c.Param("id")), in)
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, filter)
}

// PluginHostUpdateFilter 修改规则。
func (h *PluginHandler) PluginHostUpdateFilter(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	var in plugin.HostFilterInput
	if err := c.Bind(&in); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	err := svc.PluginHostUpdateFilter(c.Request().Context(), strings.TrimSpace(c.Param("id")),
		strings.TrimSpace(c.Param("filterId")), in)
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"status": http.StatusOK})
}

// PluginHostToggleFilter 启停规则。
func (h *PluginHandler) PluginHostToggleFilter(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	var req hostFilterToggleRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	err := svc.PluginHostToggleFilter(c.Request().Context(), strings.TrimSpace(c.Param("id")),
		strings.TrimSpace(c.Param("filterId")), req.Enabled)
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"status": http.StatusOK})
}

// PluginHostDeleteFilter 删除规则。
func (h *PluginHandler) PluginHostDeleteFilter(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	revert := strings.EqualFold(strings.TrimSpace(c.QueryParam("revert")), "true")
	err := svc.PluginHostDeleteFilter(c.Request().Context(), strings.TrimSpace(c.Param("id")),
		strings.TrimSpace(c.Param("filterId")), revert)
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"status": http.StatusOK})
}

// ---------------------------------------------------------------------------
// 站点凭证
// ---------------------------------------------------------------------------

// PluginHostCredentials 读取声明站点凭证字段；accountId 非空 = 读指定账号，否则默认账号。
func (h *PluginHandler) PluginHostCredentials(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	ctx := c.Request().Context()
	pluginID := strings.TrimSpace(c.Param("id"))
	site := strings.TrimSpace(c.QueryParam("site"))
	accountID := strings.TrimSpace(c.QueryParam("accountId"))
	var values map[string]string
	var err error
	if accountID != "" {
		values, err = svc.PluginHostCredentialsForAccount(ctx, pluginID, site, accountID)
	} else {
		values, err = svc.PluginHostCredentials(ctx, pluginID, site)
	}
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	if values == nil {
		values = map[string]string{}
	}
	return c.JSON(http.StatusOK, map[string]any{"values": values})
}

// PluginHostCredentialAccounts 列出声明站点凭证库账号（不含明文）。
func (h *PluginHandler) PluginHostCredentialAccounts(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	accounts, err := svc.PluginHostCredentialAccounts(c.Request().Context(), strings.TrimSpace(c.Param("id")),
		strings.TrimSpace(c.QueryParam("site")))
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	if accounts == nil {
		accounts = []plugin.HostCredentialAccount{}
	}
	return c.JSON(http.StatusOK, map[string]any{"accounts": accounts})
}

// PluginHostRSSHub 读取宿主 RSSHub 实例配置。
func (h *PluginHandler) PluginHostRSSHub(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	cfg, err := svc.PluginHostRSSHub(c.Request().Context(), strings.TrimSpace(c.Param("id")))
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, cfg)
}

// PluginHostSaveCredentials 写入声明站点凭证字段。
func (h *PluginHandler) PluginHostSaveCredentials(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	var req hostCredentialsRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	err := svc.PluginHostSaveCredentials(c.Request().Context(), strings.TrimSpace(c.Param("id")),
		strings.TrimSpace(c.QueryParam("site")), req.Values)
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"status": http.StatusOK})
}

type hostImpressionsRequest struct {
	EntryIDs []string `json:"entryIds"`
}

type hostDwellRequest struct {
	DwellMs int64 `json:"dwellMs"`
}

// PluginHostRecordImpressions 上报推荐曝光（entries:write）。
func (h *PluginHandler) PluginHostRecordImpressions(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	var req hostImpressionsRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "entryIds 非法"})
	}
	recorded, err := svc.PluginHostRecordImpressions(c.Request().Context(), strings.TrimSpace(c.Param("id")), req.EntryIDs)
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"recorded": recorded})
}

// PluginHostRecordDwell 上报停留时长（entries:write）。
func (h *PluginHandler) PluginHostRecordDwell(c echo.Context) error {
	svc, ok := h.hostWriteService(c)
	if !ok {
		return nil
	}
	var req hostDwellRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "dwellMs 非法"})
	}
	err := svc.PluginHostRecordDwell(c.Request().Context(), strings.TrimSpace(c.Param("id")),
		strings.TrimSpace(c.Param("entryId")), req.DwellMs)
	if err != nil {
		return h.writeHostWriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"recorded": true})
}
