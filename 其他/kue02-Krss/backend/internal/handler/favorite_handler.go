package handler

import (
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/labstack/echo/v4"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/service"
)

type favoriteItemResponse struct {
	ID           string  `json:"id"`
	Source       string  `json:"source"`
	SourceItemID string  `json:"sourceItemId"`
	Title        string  `json:"title"`
	URL          string  `json:"url"`
	Author       string  `json:"author"`
	AuthorURL    string  `json:"authorUrl,omitempty"`
	CoverURL     string  `json:"coverUrl,omitempty"`
	Summary      string  `json:"summary,omitempty"`
	Folder       string  `json:"folder,omitempty"`
	Kind         string  `json:"kind"`
	KindSource   string  `json:"kindSource"`
	PublishedAt  *string `json:"publishedAt,omitempty"`
	SavedAt      string  `json:"savedAt"`
	// Stats 插件来源附带的条目统计元数据（语言/星标/协议/更新时间/最新版本等）。
	Stats json.RawMessage `json:"stats,omitempty"`
}

func favoriteToResponse(item model.Favorite) favoriteItemResponse {
	resp := favoriteItemResponse{
		ID:           idToString(item.ID),
		Source:       item.Source,
		SourceItemID: item.SourceItemID,
		Title:        item.Title,
		URL:          item.URL,
		Author:       item.Author,
		AuthorURL:    item.AuthorURL,
		CoverURL:     item.CoverURL,
		Summary:      item.Summary,
		Folder:       item.Folder,
		Kind:         item.Kind,
		KindSource:   item.KindSource,
	}
	// 旧数据可能残留零值 saved_at：回退 publishedAt / updatedAt / createdAt，绝不返回 0001-01-01。
	saved := item.SavedAt
	if saved.IsZero() {
		switch {
		case item.PublishedAt != nil && !item.PublishedAt.IsZero():
			saved = *item.PublishedAt
		case !item.UpdatedAt.IsZero():
			saved = item.UpdatedAt
		case !item.CreatedAt.IsZero():
			saved = item.CreatedAt
		default:
			saved = time.Now().UTC()
		}
	}
	resp.SavedAt = saved.UTC().Format(time.RFC3339)
	if item.PublishedAt != nil && !item.PublishedAt.IsZero() {
		published := item.PublishedAt.UTC().Format(time.RFC3339)
		resp.PublishedAt = &published
	}
	if raw := strings.TrimSpace(item.Stats); raw != "" && json.Valid([]byte(raw)) {
		resp.Stats = json.RawMessage(raw)
	}
	return resp
}

type favoriteSyncRequest struct {
	Source string `json:"source"`
}

type favoriteAccountRefreshRequest struct {
	Source string `json:"source"`
}

type favoriteKindRequest struct {
	// Kind = auto/video/article/picture/podcast/notification/social/other；auto 恢复自动识别，其余记为手动标注。
	Kind string `json:"kind"`
}

type favoritePublicAccountRequest struct {
	Source string `json:"source"`
	Input  string `json:"input"`
	Label  string `json:"label"`
}

type favoriteAIRequest struct {
	// Force 为 true 时忽略缓存重新生成；缺省 false。
	Force bool `json:"force"`
}

// FavoriteHandler 「收藏」视图：聚合 B站 / 知乎 / X 上自己的收藏。
// 没有已读/未读状态，唯一的写操作是「取消收藏」——先回原平台取消，再删本地。
type FavoriteHandler struct {
	service service.FavoriteService
}

func NewFavoriteHandler(svc service.FavoriteService) *FavoriteHandler {
	return &FavoriteHandler{service: svc}
}

func (h *FavoriteHandler) RegisterRoutes(g *echo.Group) {
	g.GET("/favorites", h.List)
	g.GET("/favorites/status", h.Status)
	g.GET("/favorites/count", h.Count)
	g.POST("/favorites/sync", h.Sync)
	g.POST("/favorites/accounts/:accountId/refresh", h.RefreshAccount)
	g.GET("/favorites/public-accounts", h.PublicAccounts)
	g.POST("/favorites/public-accounts", h.AddPublicAccount)
	g.DELETE("/favorites/public-accounts/:accountId", h.DeletePublicAccount)
	g.POST("/favorites/scopes/:id/load-more", h.LoadMoreScope)
	g.GET("/favorites/:id", h.Get)
	g.GET("/favorites/:id/content", h.Content)
	g.PATCH("/favorites/:id", h.UpdateKind)
	g.DELETE("/favorites/:id", h.Remove)
	g.POST("/favorites/:id/translate", h.Translate)
	g.POST("/favorites/:id/summarize", h.Summarize)
	g.GET("/favorites/:id/ai", h.FavoriteAI)
}

// List 分页列出收藏（?source=&q=&limit=&offset=）。
func (h *FavoriteHandler) List(c echo.Context) error {
	limit, _ := strconv.Atoi(c.QueryParam("limit"))
	offset, _ := strconv.Atoi(c.QueryParam("offset"))
	result, err := h.service.List(c.Request().Context(), repository.FavoriteListParams{
		Source:  c.QueryParam("source"),
		Kind:    c.QueryParam("kind"),
		Account: c.QueryParam("account"),
		Folder:  c.QueryParam("folder"),
		Query:   c.QueryParam("q"),
		Limit:   limit,
		Offset:  offset,
	})
	if err != nil {
		return writeFavoriteError(c, err)
	}
	items := make([]favoriteItemResponse, 0, len(result.Items))
	for _, item := range result.Items {
		items = append(items, favoriteToResponse(item))
	}
	return c.JSON(http.StatusOK, map[string]any{
		"items":      items,
		"total":      result.Total,
		"counts":     result.Counts,
		"kindCounts": result.KindCounts,
		"folders":    result.Folders,
		"scopes":     result.Scopes,
	})
}

// LoadMoreScope 按持久化游标继续加载某个收藏夹/列表的下一页（按需加载更多）。
//
// @Summary 继续加载收藏范围下一页
// @Description 按持久化分页游标拉取收藏夹/列表下一页并入库；平台风控冷却中返回 429。
// @Tags 收藏
// @Produce json
// @Param id path int true "收藏范围 ID"
// @Success 200 {object} service.FavoriteScopeLoadResult
// @Failure 400 {object} map[string]any
// @Failure 404 {object} map[string]any
// @Failure 429 {object} map[string]any
// @Router /api/favorites/scopes/{id}/load-more [post]
func (h *FavoriteHandler) LoadMoreScope(c echo.Context) error {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return Error(c, http.StatusBadRequest, "收藏夹范围 id 不合法")
	}
	result, err := h.service.LoadMoreScope(c.Request().Context(), id)
	if err != nil {
		return writeFavoriteError(c, err)
	}
	return c.JSON(http.StatusOK, result)
}

func (h *FavoriteHandler) Get(c echo.Context) error {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return Error(c, http.StatusBadRequest, "收藏 id 不合法")
	}
	item, err := h.service.Get(c.Request().Context(), id)
	if err != nil {
		return writeFavoriteError(c, err)
	}
	return c.JSON(http.StatusOK, favoriteToResponse(item))
}

// Content 按收藏当前内容形态返回详情页要加载的内容（文章正文 HTML / 音乐音频地址）。
func (h *FavoriteHandler) Content(c echo.Context) error {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return Error(c, http.StatusBadRequest, "收藏 id 不合法")
	}
	content, err := h.service.ResolveContent(c.Request().Context(), id)
	if err != nil {
		return writeFavoriteError(c, err)
	}
	return c.JSON(http.StatusOK, content)
}

func (h *FavoriteHandler) Status(c echo.Context) error {
	sources, err := h.service.Status(c.Request().Context())
	if err != nil {
		return writeFavoriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"sources": sources})
}

func (h *FavoriteHandler) Count(c echo.Context) error {
	total, err := h.service.Count(c.Request().Context())
	if err != nil {
		return writeFavoriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"total": total})
}

func (h *FavoriteHandler) Sync(c echo.Context) error {
	var req favoriteSyncRequest
	if err := c.Bind(&req); err != nil {
		return Error(c, http.StatusBadRequest, "请求格式不正确")
	}
	results, err := h.service.Sync(c.Request().Context(), req.Source)
	if err != nil {
		return writeFavoriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"results": results})
}

// RefreshAccount 只刷新指定账号（Cookie 账号或公开主页来源）自己的收藏；
// 公开主页账号会顺带刷新昵称/头像。不影响同来源其他账号的收藏。
func (h *FavoriteHandler) RefreshAccount(c echo.Context) error {
	var req favoriteAccountRefreshRequest
	if err := c.Bind(&req); err != nil {
		return Error(c, http.StatusBadRequest, "请求格式不正确")
	}
	accountID := strings.TrimSpace(c.Param("accountId"))
	if accountID == "" {
		return Error(c, http.StatusBadRequest, "账号 id 不合法")
	}
	result, err := h.service.SyncAccount(c.Request().Context(), req.Source, accountID)
	if err != nil {
		return writeFavoriteError(c, err)
	}
	return c.JSON(http.StatusOK, result)
}

// PublicAccounts 列出已配置的公开主页/收藏夹来源。
func (h *FavoriteHandler) PublicAccounts(c echo.Context) error {
	accounts, err := h.service.ListPublicAccounts(c.Request().Context())
	if err != nil {
		return writeFavoriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"accounts": accounts})
}

// AddPublicAccount 添加公开主页来源（由插件解析）。
func (h *FavoriteHandler) AddPublicAccount(c echo.Context) error {
	var req favoritePublicAccountRequest
	if err := c.Bind(&req); err != nil {
		return Error(c, http.StatusBadRequest, "请求格式不正确")
	}
	account, err := h.service.AddPublicAccount(c.Request().Context(), req.Source, req.Input, req.Label)
	if err != nil {
		return writeFavoriteError(c, err)
	}
	return c.JSON(http.StatusCreated, account)
}

// DeletePublicAccount 删除公开主页来源。
func (h *FavoriteHandler) DeletePublicAccount(c echo.Context) error {
	accountID := c.Param("accountId")
	if accountID == "" {
		return Error(c, http.StatusBadRequest, "公开来源 id 不合法")
	}
	if err := h.service.DeletePublicAccount(c.Request().Context(), accountID); err != nil {
		return writeFavoriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]bool{"ok": true})
}

// UpdateKind 手动标注 / 自动识别一条收藏的内容形态。
func (h *FavoriteHandler) UpdateKind(c echo.Context) error {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return Error(c, http.StatusBadRequest, "收藏 id 不合法")
	}
	var req favoriteKindRequest
	if err := c.Bind(&req); err != nil {
		return Error(c, http.StatusBadRequest, "请求格式不正确")
	}
	item, err := h.service.SetKind(c.Request().Context(), id, req.Kind)
	if err != nil {
		return writeFavoriteError(c, err)
	}
	return c.JSON(http.StatusOK, favoriteToResponse(item))
}

func (h *FavoriteHandler) Remove(c echo.Context) error {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return Error(c, http.StatusBadRequest, "收藏 id 不合法")
	}
	if err := h.service.Remove(c.Request().Context(), id); err != nil {
		return writeFavoriteError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"removed": true})
}

// Translate 翻译一条收藏（标题 / 摘要 / 正文），结果按收藏 + 语言缓存。
//
// @Summary 翻译收藏
// @Description 复用宿主 AI 配置翻译收藏标题、摘要、正文；缓存命中且原文未变直接返回，force=true 重算。
// @Tags 收藏
// @Produce json
// @Param id path int true "收藏 ID"
// @Param body body favoriteAIRequest false "重算开关"
// @Success 200 {object} service.FavoriteAITranslationResult
// @Failure 400 {object} map[string]any
// @Failure 404 {object} map[string]any
// @Failure 502 {object} map[string]any
// @Router /api/favorites/{id}/translate [post]
func (h *FavoriteHandler) Translate(c echo.Context) error {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return Error(c, http.StatusBadRequest, "收藏 id 不合法")
	}
	var req favoriteAIRequest
	_ = c.Bind(&req)
	result, err := h.service.TranslateFavorite(c.Request().Context(), id, req.Force)
	if err != nil {
		return writeFavoriteError(c, err)
	}
	return c.JSON(http.StatusOK, result)
}

// Summarize 总结一条收藏；优先以已缓存译文作为输入。
//
// @Summary 总结收藏
// @Description 复用宿主 AI 配置生成收藏摘要；缓存命中且原文未变直接返回，force=true 重算。
// @Tags 收藏
// @Produce json
// @Param id path int true "收藏 ID"
// @Param body body favoriteAIRequest false "重算开关"
// @Success 200 {object} service.FavoriteAISummaryResult
// @Failure 400 {object} map[string]any
// @Failure 404 {object} map[string]any
// @Failure 502 {object} map[string]any
// @Router /api/favorites/{id}/summarize [post]
func (h *FavoriteHandler) Summarize(c echo.Context) error {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return Error(c, http.StatusBadRequest, "收藏 id 不合法")
	}
	var req favoriteAIRequest
	_ = c.Bind(&req)
	result, err := h.service.SummarizeFavorite(c.Request().Context(), id, req.Force)
	if err != nil {
		return writeFavoriteError(c, err)
	}
	return c.JSON(http.StatusOK, result)
}

// FavoriteAI 只读收藏 AI 缓存（译文 / 摘要），不触发生成。
//
// @Summary 读取收藏 AI 缓存
// @Description 返回已缓存的译文与摘要；未生成过的字段为空字符串，不触发模型调用。
// @Tags 收藏
// @Produce json
// @Param id path int true "收藏 ID"
// @Success 200 {object} service.FavoriteAIView
// @Failure 404 {object} map[string]any
// @Router /api/favorites/{id}/ai [get]
func (h *FavoriteHandler) FavoriteAI(c echo.Context) error {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return Error(c, http.StatusBadRequest, "收藏 id 不合法")
	}
	result, err := h.service.GetFavoriteAI(c.Request().Context(), id)
	if err != nil {
		return writeFavoriteError(c, err)
	}
	return c.JSON(http.StatusOK, result)
}

func writeFavoriteError(c echo.Context, err error) error {
	switch {
	case errors.Is(err, service.ErrFavoriteNotFound):
		return Error(c, http.StatusNotFound, err.Error())
	case errors.Is(err, service.ErrFavoriteScopeNotFound):
		return Error(c, http.StatusNotFound, err.Error())
	case errors.Is(err, service.ErrFavoriteCooldown):
		return Error(c, http.StatusTooManyRequests, err.Error())
	case errors.Is(err, service.ErrFavoriteSourceUnknown):
		return Error(c, http.StatusBadRequest, err.Error())
	case errors.Is(err, service.ErrFavoriteInvalidKind):
		return Error(c, http.StatusBadRequest, err.Error())
	case errors.Is(err, service.ErrFavoritePublicInvalidInput), errors.Is(err, service.ErrFavoritePublicUnsupported):
		return Error(c, http.StatusBadRequest, err.Error())
	case errors.Is(err, service.ErrFavoritePublicAccountNotFound), errors.Is(err, service.ErrFavoriteAccountNotFound):
		return Error(c, http.StatusNotFound, err.Error())
	case errors.Is(err, service.ErrFavoriteLoginRequired):
		return Error(c, http.StatusBadRequest, err.Error())
	case errors.Is(err, service.ErrFavoriteAINotConfigured):
		return Error(c, http.StatusBadRequest, err.Error())
	case errors.Is(err, service.ErrFavoriteAIUpstream):
		return Error(c, http.StatusBadGateway, err.Error())
	case errors.Is(err, service.ErrFavoriteRiskControl):
		return Error(c, http.StatusTooManyRequests, err.Error())
	default:
		// 适配器返回的错误消息（平台报错 / 网络失败）直接透给前端 toast
		return Error(c, http.StatusBadGateway, err.Error())
	}
}
