package handler

import (
	"context"
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"github.com/labstack/echo/v4"

	"krss/backend/internal/service"
)

// 评论区接口（comments.provider）：条目顶层评论 + 楼中楼回复。
// 宿主按条目原文 URL 匹配评论来源；插件失败归一成 CommentError 随 200 返回，不抛 5xx。

const (
	commentMaxCursorLen = 4096
	commentMaxRootIDLen = 256
	commentMaxSortLen   = 32
)

type commentRequest struct {
	Sort   string `json:"sort"`
	Cursor string `json:"cursor"`
}

type commentReplyRequest struct {
	RootID string `json:"rootId"`
	Sort   string `json:"sort"`
	Cursor string `json:"cursor"`
}

// favoriteCommentResolver 收藏详情的评论目标（favorite:<id>）：用类型断言接，不往
// PluginService 接口加方法逼所有 mock 跟着改（同 PluginNet / PluginCredentials）。
type favoriteCommentResolver interface {
	FavoriteComments(ctx context.Context, favoriteID int64, req service.CommentQuery) (*service.CommentsResult, error)
	FavoriteCommentReplies(ctx context.Context, favoriteID int64, req service.CommentReplyQuery) (*service.CommentsResult, error)
}

// parseFavoriteCommentRef 解析 `favorite:<id>`；不是该前缀返回 ok=false。
func parseFavoriteCommentRef(raw string) (id int64, ok bool, err error) {
	const prefix = "favorite:"
	if !strings.HasPrefix(raw, prefix) {
		return 0, false, nil
	}
	id, err = strconv.ParseInt(strings.TrimPrefix(raw, prefix), 10, 64)
	if err != nil || id <= 0 {
		return 0, true, service.ErrInvalid
	}
	return id, true, nil
}

// EntryComments 拉取某条目顶层评论。
//
// @Summary 条目顶层评论
// @Description 按条目原文 URL 匹配已启用、已授权的评论来源，分页拉取顶层评论；未命中可用来源回 available:false。
// @Tags comments
// @Produce json
// @Param id path string true "条目 ID 或 favorite:<id>"
// @Param body body commentRequest false "排序与分页游标"
// @Success 200 {object} service.CommentsResult
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /api/entries/{id}/comments [post]
func (h *PluginHandler) EntryComments(c echo.Context) error {
	rawID, rawErr := url.PathUnescape(c.Param("id"))
	if rawErr != nil {
		return Error(c, http.StatusBadRequest, "条目 id 不合法")
	}
	favoriteID, isFavorite, refErr := parseFavoriteCommentRef(rawID)
	var id int64
	if !isFavorite {
		parsed, err := parseIDParam(c, "id")
		if err != nil || parsed <= 0 {
			return Error(c, http.StatusBadRequest, "条目 id 不合法")
		}
		id = parsed
	} else if refErr != nil {
		return Error(c, http.StatusBadRequest, "条目 id 不合法")
	}
	var req commentRequest
	if c.Request().ContentLength > 0 {
		if err := c.Bind(&req); err != nil {
			return Error(c, http.StatusBadRequest, "请求格式不正确")
		}
	}
	if len(req.Sort) > commentMaxSortLen || len(req.Cursor) > commentMaxCursorLen {
		return Error(c, http.StatusBadRequest, "请求参数过长")
	}
	q := service.CommentQuery{Sort: req.Sort, Cursor: req.Cursor}
	var result *service.CommentsResult
	var err error
	if isFavorite {
		resolver, ok := h.service.(favoriteCommentResolver)
		if !ok {
			return writeServiceError(c, service.ErrNotFound)
		}
		result, err = resolver.FavoriteComments(c.Request().Context(), favoriteID, q)
	} else {
		result, err = h.service.EntryComments(c.Request().Context(), id, q)
	}
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, result)
}

// EntryCommentReplies 拉取某顶层评论的楼中楼回复。
//
// @Summary 评论楼中楼回复
// @Description 按顶层评论 ID 分页拉取楼中楼回复；rootId 为空回 400。
// @Tags comments
// @Produce json
// @Param id path string true "条目 ID 或 favorite:<id>"
// @Param body body commentReplyRequest true "顶层评论 ID、排序与分页游标"
// @Success 200 {object} service.CommentsResult
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /api/entries/{id}/comments/replies [post]
func (h *PluginHandler) EntryCommentReplies(c echo.Context) error {
	rawID, rawErr := url.PathUnescape(c.Param("id"))
	if rawErr != nil {
		return Error(c, http.StatusBadRequest, "条目 id 不合法")
	}
	favoriteID, isFavorite, refErr := parseFavoriteCommentRef(rawID)
	var id int64
	if !isFavorite {
		parsed, err := parseIDParam(c, "id")
		if err != nil || parsed <= 0 {
			return Error(c, http.StatusBadRequest, "条目 id 不合法")
		}
		id = parsed
	} else if refErr != nil {
		return Error(c, http.StatusBadRequest, "条目 id 不合法")
	}
	var req commentReplyRequest
	if c.Request().ContentLength > 0 {
		if err := c.Bind(&req); err != nil {
			return Error(c, http.StatusBadRequest, "请求格式不正确")
		}
	}
	if len(req.RootID) > commentMaxRootIDLen || len(req.Sort) > commentMaxSortLen || len(req.Cursor) > commentMaxCursorLen {
		return Error(c, http.StatusBadRequest, "请求参数过长")
	}
	q := service.CommentReplyQuery{RootID: req.RootID, Sort: req.Sort, Cursor: req.Cursor}
	var result *service.CommentsResult
	var err error
	if isFavorite {
		resolver, ok := h.service.(favoriteCommentResolver)
		if !ok {
			return writeServiceError(c, service.ErrNotFound)
		}
		result, err = resolver.FavoriteCommentReplies(c.Request().Context(), favoriteID, q)
	} else {
		result, err = h.service.EntryCommentReplies(c.Request().Context(), id, q)
	}
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, result)
}
