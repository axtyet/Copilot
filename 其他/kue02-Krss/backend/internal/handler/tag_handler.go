package handler

import (
	"context"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/labstack/echo/v4"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

const (
	tagEntriesDefaultLimit = 50
	tagEntriesMaxLimit     = 100
	tagManualMaxCount      = 20
)

// tagEntryReader 标签条目页所需的条目录入（EntryRepository 实现）。
type tagEntryReader interface {
	GetByIDs(ctx context.Context, ids []int64) ([]model.Entry, error)
}

// TagHandler Jev 受控标签库 HTTP 层：列表 / 新建 / 改名与偏好 / 合并 / 归档 / 条目手动打标。
type TagHandler struct {
	service service.TagService
	entries tagEntryReader
}

func NewTagHandler(tagService service.TagService, entries tagEntryReader) *TagHandler {
	return &TagHandler{service: tagService, entries: entries}
}

func (h *TagHandler) RegisterRoutes(g *echo.Group) {
	g.GET("/tags", h.List)
	g.POST("/tags", h.Create)
	g.PATCH("/tags/:id", h.Update)
	g.DELETE("/tags/:id", h.Delete)
	g.POST("/tags/:id/merge", h.Merge)
	g.GET("/tags/:id/entries", h.ListEntries)
	// 条目级标签：查看与手动设置（Jev 自动候选之外的唯一人工入口）。
	g.GET("/entries/:id/tags", h.ListEntryTags)
	g.PUT("/entries/:id/tags", h.SetEntryTags)
}

type tagResponse struct {
	ID          string   `json:"id"`
	Name        string   `json:"name"`
	Slug        string   `json:"slug"`
	Type        string   `json:"type"`
	Aliases     []string `json:"aliases"`
	Description string   `json:"description"`
	RefCount    int      `json:"refCount"`
	Status      string   `json:"status"`
	MergedInto  *string  `json:"mergedInto,omitempty"`
	Preference  string   `json:"preference"`
	FirstSeenAt string   `json:"firstSeenAt"`
	CreatedAt   string   `json:"createdAt"`
	UpdatedAt   string   `json:"updatedAt"`
}

func toTagResponse(tag repository.Tag) tagResponse {
	out := tagResponse{
		ID:          strconv.FormatInt(tag.ID, 10),
		Name:        tag.Name,
		Slug:        tag.Slug,
		Type:        tag.Type,
		Aliases:     tag.Aliases,
		Description: tag.Description,
		RefCount:    tag.RefCount,
		Status:      tag.Status,
		Preference:  tag.Preference,
		FirstSeenAt: formatTagTime(tag.FirstSeenAt),
		CreatedAt:   formatTagTime(tag.CreatedAt),
		UpdatedAt:   formatTagTime(tag.UpdatedAt),
	}
	if out.Aliases == nil {
		out.Aliases = []string{}
	}
	if tag.MergedInto != nil {
		id := strconv.FormatInt(*tag.MergedInto, 10)
		out.MergedInto = &id
	}
	return out
}

func formatTagTime(t time.Time) string {
	if t.IsZero() {
		return ""
	}
	return t.UTC().Format(time.RFC3339)
}

type entryTagResponse struct {
	Tag        tagResponse `json:"tag"`
	Source     string      `json:"source"`
	Confidence float64     `json:"confidence"`
}

func toEntryTagResponse(tags []repository.EntryTag) []entryTagResponse {
	out := make([]entryTagResponse, 0, len(tags))
	for _, item := range tags {
		out = append(out, entryTagResponse{Tag: toTagResponse(item.Tag), Source: item.Source, Confidence: item.Confidence})
	}
	return out
}

// List 标签库列表；默认只返回 active（以及达到 3 条门槛的候选），includeCandidates=true 连未转正候选一起返回。
func (h *TagHandler) List(c echo.Context) error {
	include := c.QueryParam("includeCandidates") == "true"
	tags, err := h.service.ListTags(c.Request().Context(), include)
	if err != nil {
		logger.Error("tags list failed", "module", "handler", "action", "list", "resource", "tag", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}
	out := make([]tagResponse, 0, len(tags))
	for _, tag := range tags {
		out = append(out, toTagResponse(tag))
	}
	return c.JSON(http.StatusOK, map[string]any{"tags": out})
}

type createTagRequest struct {
	Name        string `json:"name"`
	Type        string `json:"type"`
	Description string `json:"description"`
}

func (h *TagHandler) Create(c echo.Context) error {
	var req createTagRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request body"})
	}
	tag, err := h.service.CreateTag(c.Request().Context(), req.Name, req.Type, req.Description)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusCreated, toTagResponse(tag))
}

type updateTagRequest struct {
	Name        *string  `json:"name"`
	Type        *string  `json:"type"`
	Description *string  `json:"description"`
	Preference  *string  `json:"preference"`
	Status      *string  `json:"status"`
	Aliases     []string `json:"aliases"`
}

func (h *TagHandler) Update(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	var req updateTagRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request body"})
	}
	tag, err := h.service.UpdateTag(c.Request().Context(), id, service.TagPatch{
		Name:        req.Name,
		Type:        req.Type,
		Description: req.Description,
		Preference:  req.Preference,
		Status:      req.Status,
		Aliases:     req.Aliases,
	})
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, toTagResponse(tag))
}

func (h *TagHandler) Delete(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	if err := h.service.DeleteTag(c.Request().Context(), id); err != nil {
		return writeServiceError(c, err)
	}
	return c.NoContent(http.StatusNoContent)
}

type mergeTagRequest struct {
	TargetID string `json:"targetId"`
}

func (h *TagHandler) Merge(c echo.Context) error {
	sourceID, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	var req mergeTagRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request body"})
	}
	targetID, err := strconv.ParseInt(strings.TrimSpace(req.TargetID), 10, 64)
	if err != nil || targetID <= 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid targetId"})
	}
	if err := h.service.MergeTags(c.Request().Context(), sourceID, targetID); err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]bool{"merged": true})
}

// ListEntries 标签下的条目分页：按发布时间倒序；返回前端可直接渲染的完整条目响应。
func (h *TagHandler) ListEntries(c echo.Context) error {
	tagID, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	limit := tagEntriesDefaultLimit
	if raw := c.QueryParam("limit"); raw != "" {
		if parsed, perr := strconv.Atoi(raw); perr == nil && parsed > 0 && parsed <= tagEntriesMaxLimit {
			limit = parsed
		}
	}
	offset := 0
	if raw := c.QueryParam("offset"); raw != "" {
		if parsed, perr := strconv.Atoi(raw); perr == nil && parsed >= 0 {
			offset = parsed
		}
	}
	ids, total, err := h.service.ListTagEntries(c.Request().Context(), tagID, limit, offset)
	if err != nil {
		return writeServiceError(c, err)
	}
	entries, err := h.entries.GetByIDs(c.Request().Context(), ids)
	if err != nil {
		logger.Error("tag entries load failed", "module", "handler", "action", "list", "resource", "entry", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}
	byID := make(map[int64]model.Entry, len(entries))
	for _, entry := range entries {
		byID[entry.ID] = entry
	}
	out := make([]entryResponse, 0, len(ids))
	for _, id := range ids {
		if entry, ok := byID[id]; ok {
			out = append(out, toEntryResponse(entry))
		}
	}
	return c.JSON(http.StatusOK, map[string]any{"entries": out, "total": total})
}

// ListEntryTags 返回单条目的受控标签（含来源与置信度）。
func (h *TagHandler) ListEntryTags(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	tags, err := h.service.GetEntryTags(c.Request().Context(), id)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"tags": toEntryTagResponse(tags)})
}

type setEntryTagsRequest struct {
	TagIDs []string `json:"tagIds"`
}

func (h *TagHandler) SetEntryTags(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	var req setEntryTagsRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request body"})
	}
	if len(req.TagIDs) > tagManualMaxCount {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "too many tags"})
	}
	ids := make([]int64, 0, len(req.TagIDs))
	for _, raw := range req.TagIDs {
		tagID, perr := strconv.ParseInt(strings.TrimSpace(raw), 10, 64)
		if perr != nil || tagID <= 0 {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid tag id"})
		}
		ids = append(ids, tagID)
	}
	tags, err := h.service.SetEntryTags(c.Request().Context(), id, ids)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, map[string]any{"tags": toEntryTagResponse(tags)})
}
