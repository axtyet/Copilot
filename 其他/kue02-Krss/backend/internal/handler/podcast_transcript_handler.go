package handler

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"time"

	"github.com/labstack/echo/v4"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

// PodcastTranscriptHandler 提供播客字幕查询、订阅源拉取与语音识别生成接口。
type PodcastTranscriptHandler struct {
	service service.PodcastTranscriptService
}

func NewPodcastTranscriptHandler(service service.PodcastTranscriptService) *PodcastTranscriptHandler {
	return &PodcastTranscriptHandler{service: service}
}

func (h *PodcastTranscriptHandler) RegisterRoutes(g *echo.Group) {
	g.GET("/podcast/entries/:entryId/transcript", h.GetStatus)
	g.POST("/podcast/entries/:entryId/transcript/fetch", h.Fetch)
	g.POST("/podcast/entries/:entryId/transcript/generate", h.Generate)
	g.POST("/podcast/entries/:entryId/transcript/cancel", h.Cancel)
	g.POST("/podcast/entries/:entryId/transcript/select", h.Select)
	g.POST("/podcast/entries/:entryId/transcript/translate", h.Translate)
	g.POST("/podcast/entries/:entryId/transcript/translate/cancel", h.CancelTranslation)
	g.GET("/podcast/transcript/options", h.GetOptions)
}

type transcriptResponse struct {
	EntryID   string                           `json:"entryId"`
	Source    string                           `json:"source"`
	Format    string                           `json:"format"`
	Language  string                           `json:"language"`
	Text      string                           `json:"text"`
	Segments  []model.PodcastTranscriptSegment `json:"segments"`
	Model     string                           `json:"model,omitempty"`
	Provider  string                           `json:"provider,omitempty"`
	UpdatedAt string                           `json:"updatedAt"`
}

type transcriptJobResponse struct {
	EntryID   string `json:"entryId"`
	Status    string `json:"status"`
	Engine    string `json:"engine"`
	Step      string `json:"step"`
	Progress  int    `json:"progress"`
	Error     string `json:"error,omitempty"`
	Language  string `json:"language,omitempty"`
	Model     string `json:"model,omitempty"`
	Provider  string `json:"provider,omitempty"`
	StartedAt string `json:"startedAt"`
	UpdatedAt string `json:"updatedAt"`
}

type transcriptVariantResponse struct {
	Source       string `json:"source"`
	Format       string `json:"format"`
	Language     string `json:"language"`
	SegmentCount int    `json:"segmentCount"`
	UpdatedAt    string `json:"updatedAt"`
}

type transcriptTranslationResponse struct {
	EntryID    string    `json:"entryId"`
	Source     string    `json:"source"`
	TargetLang string    `json:"targetLang"`
	Mode       string    `json:"mode"`
	Segments   []string  `json:"segments"`
	Text       string    `json:"text"`
	Provider   string    `json:"provider,omitempty"`
	Model      string    `json:"model,omitempty"`
	Complete   bool      `json:"complete"`
	UpdatedAt  time.Time `json:"updatedAt"`
}

type transcriptTranslationJobResponse struct {
	EntryID    string   `json:"entryId"`
	Status     string   `json:"status"`
	Source     string   `json:"source"`
	TargetLang string   `json:"targetLang"`
	Mode       string   `json:"mode"`
	Step       string   `json:"step"`
	Progress   int      `json:"progress"`
	Error      string   `json:"error,omitempty"`
	Provider   string   `json:"provider,omitempty"`
	Model      string   `json:"model,omitempty"`
	Segments   []string `json:"segments"`
	StartedAt  string   `json:"startedAt"`
	UpdatedAt  string   `json:"updatedAt"`
}

type transcriptStatusResponse struct {
	EntryID        string                            `json:"entryId"`
	Transcript     *transcriptResponse               `json:"transcript"`
	Variants       []transcriptVariantResponse       `json:"variants"`
	Sources        []model.PodcastTranscriptSource   `json:"sources"`
	Job            *transcriptJobResponse            `json:"job"`
	Translations   []transcriptTranslationResponse   `json:"translations"`
	TranslationJob *transcriptTranslationJobResponse `json:"translationJob"`
}

type transcriptFetchRequest struct {
	SourceURL string `json:"sourceUrl"`
}

type transcriptSelectRequest struct {
	Source string `json:"source"`
}

type transcriptCancelTranslationRequest struct {
	Save bool `json:"save"`
}

func toTranscriptStatusResponse(status *service.PodcastTranscriptStatus) transcriptStatusResponse {
	if status == nil {
		return transcriptStatusResponse{
			Variants:     []transcriptVariantResponse{},
			Sources:      []model.PodcastTranscriptSource{},
			Translations: []transcriptTranslationResponse{},
		}
	}
	sources := status.Sources
	if sources == nil {
		sources = []model.PodcastTranscriptSource{}
	}
	variants := make([]transcriptVariantResponse, 0, len(status.Variants))
	for _, variant := range status.Variants {
		variants = append(variants, transcriptVariantResponse{
			Source:       variant.Source,
			Format:       variant.Format,
			Language:     variant.Language,
			SegmentCount: variant.SegmentCount,
			UpdatedAt:    variant.UpdatedAt.UTC().Format(time.RFC3339),
		})
	}
	translations := make([]transcriptTranslationResponse, 0, len(status.Translations))
	for _, item := range status.Translations {
		segments := item.Segments
		if segments == nil {
			segments = []string{}
		}
		translations = append(translations, transcriptTranslationResponse{
			EntryID:    idToString(item.EntryID),
			Source:     item.Source,
			TargetLang: item.TargetLang,
			Mode:       item.Mode,
			Segments:   segments,
			Text:       item.Text,
			Provider:   item.Provider,
			Model:      item.Model,
			Complete:   item.Complete,
			UpdatedAt:  item.UpdatedAt.UTC(),
		})
	}
	return transcriptStatusResponse{
		EntryID:        idToString(status.EntryID),
		Transcript:     toTranscriptResponse(status.Transcript),
		Variants:       variants,
		Sources:        sources,
		Job:            toTranscriptJobResponse(status.Job),
		Translations:   translations,
		TranslationJob: toTranslationJobResponse(status.TranslationJob),
	}
}

func toTranslationJobResponse(j *model.PodcastTranscriptTranslationJob) *transcriptTranslationJobResponse {
	if j == nil {
		return nil
	}
	segments := j.Segments
	if segments == nil {
		segments = []string{}
	}
	return &transcriptTranslationJobResponse{
		EntryID:    idToString(j.EntryID),
		Status:     j.Status,
		Source:     j.Source,
		TargetLang: j.TargetLang,
		Mode:       j.Mode,
		Step:       j.Step,
		Progress:   j.Progress,
		Error:      j.Error,
		Provider:   j.Provider,
		Model:      j.Model,
		Segments:   segments,
		StartedAt:  j.StartedAt.UTC().Format(time.RFC3339),
		UpdatedAt:  j.UpdatedAt.UTC().Format(time.RFC3339),
	}
}

func toTranscriptResponse(t *model.PodcastTranscript) *transcriptResponse {
	if t == nil {
		return nil
	}
	segments := t.Segments
	if segments == nil {
		segments = []model.PodcastTranscriptSegment{}
	}
	return &transcriptResponse{
		EntryID:   idToString(t.EntryID),
		Source:    t.Source,
		Format:    t.Format,
		Language:  t.Language,
		Text:      t.Text,
		Segments:  segments,
		Model:     t.Model,
		Provider:  t.Provider,
		UpdatedAt: t.UpdatedAt.UTC().Format(time.RFC3339),
	}
}

func toTranscriptJobResponse(j *model.PodcastTranscriptJob) *transcriptJobResponse {
	if j == nil {
		return nil
	}
	return &transcriptJobResponse{
		EntryID:   idToString(j.EntryID),
		Status:    j.Status,
		Engine:    j.Engine,
		Step:      j.Step,
		Progress:  j.Progress,
		Error:     j.Error,
		Language:  j.Language,
		Model:     j.Model,
		Provider:  j.Provider,
		StartedAt: j.StartedAt.UTC().Format(time.RFC3339),
		UpdatedAt: j.UpdatedAt.UTC().Format(time.RFC3339),
	}
}

func writeTranscriptError(c echo.Context, err error, entryID int64) error {
	switch {
	case errors.Is(err, service.ErrNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: "entry not found"})
	case errors.Is(err, service.ErrInvalid):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrTranscriptBusy):
		return c.JSON(http.StatusConflict, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrTranscriptUnavailable):
		return c.JSON(http.StatusUnprocessableEntity, errorResponse{Error: err.Error()})
	default:
		logger.Error("podcast transcript request failed", "module", "handler", "action", "transcript", "resource", "podcast", "result", "failed", "entry_id", entryID, "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "internal error"})
	}
}

// GetStatus godoc
// @Summary Get podcast transcript status
// @Description Get cached transcript, RSS transcript sources and current async job state.
// @Tags podcast
// @Produce json
// @Param entryId path int true "Entry ID"
// @Success 200 {object} transcriptStatusResponse
// @Router /podcast/entries/{entryId}/transcript [get]
func (h *PodcastTranscriptHandler) GetStatus(c echo.Context) error {
	entryID, err := parseIDParam(c, "entryId")
	if err != nil || entryID <= 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entryId"})
	}
	status, err := h.service.GetStatus(c.Request().Context(), entryID)
	if err != nil {
		return writeTranscriptError(c, err, entryID)
	}
	return c.JSON(http.StatusOK, toTranscriptStatusResponse(status))
}

// Fetch godoc
// @Summary Fetch podcast transcript from RSS
// @Description Start async download/parse of the episode's <podcast:transcript> source.
// @Tags podcast
// @Accept json
// @Produce json
// @Param entryId path int true "Entry ID"
// @Success 202 {object} transcriptJobResponse
// @Success 204 "Episode has no feed transcript; UI keeps empty state"
// @Router /podcast/entries/{entryId}/transcript/fetch [post]
func (h *PodcastTranscriptHandler) Fetch(c echo.Context) error {
	entryID, err := parseIDParam(c, "entryId")
	if err != nil || entryID <= 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entryId"})
	}
	var req transcriptFetchRequest
	if c.Request().Body != nil {
		if err := json.NewDecoder(c.Request().Body).Decode(&req); err != nil && !errors.Is(err, io.EOF) {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
		}
	}
	job, err := h.service.StartFeedFetch(c.Request().Context(), entryID, req.SourceURL)
	if err != nil {
		if errors.Is(err, service.ErrNoFeedTranscript) {
			// 订阅源没有声明字幕是正常情况：204 让前端保持空态，不弹 invalid 报错。
			return c.NoContent(http.StatusNoContent)
		}
		return writeTranscriptError(c, err, entryID)
	}
	return c.JSON(http.StatusAccepted, toTranscriptJobResponse(job))
}

// Generate godoc
// @Summary Generate podcast transcript with ASR
// @Description Start async cloud (OpenAI-compatible /audio/transcriptions) or local whisper.cpp transcription.
// @Tags podcast
// @Accept json
// @Produce json
// @Param entryId path int true "Entry ID"
// @Param body body service.TranscriptGenerationRequest true "ASR options"
// @Success 202 {object} transcriptJobResponse
// @Router /podcast/entries/{entryId}/transcript/generate [post]
func (h *PodcastTranscriptHandler) Generate(c echo.Context) error {
	entryID, err := parseIDParam(c, "entryId")
	if err != nil || entryID <= 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entryId"})
	}
	var req service.TranscriptGenerationRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	job, err := h.service.StartGeneration(c.Request().Context(), entryID, req)
	if err != nil {
		return writeTranscriptError(c, err, entryID)
	}
	return c.JSON(http.StatusAccepted, toTranscriptJobResponse(job))
}

// Cancel godoc
// @Summary Cancel running podcast transcript job
// @Description Cancel the processing download/ASR job for an episode (idempotent).
// @Tags podcast
// @Produce json
// @Param entryId path int true "Entry ID"
// @Success 200 {object} transcriptStatusResponse
// @Router /podcast/entries/{entryId}/transcript/cancel [post]
func (h *PodcastTranscriptHandler) Cancel(c echo.Context) error {
	entryID, err := parseIDParam(c, "entryId")
	if err != nil || entryID <= 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entryId"})
	}
	status, err := h.service.CancelJob(c.Request().Context(), entryID)
	if err != nil {
		return writeTranscriptError(c, err, entryID)
	}
	return c.JSON(http.StatusOK, toTranscriptStatusResponse(status))
}

// Select godoc
// @Summary Select active podcast transcript variant
// @Description Switch between stored feed and generated transcripts for an episode.
// @Tags podcast
// @Accept json
// @Produce json
// @Param entryId path int true "Entry ID"
// @Param body body transcriptSelectRequest true "Target source"
// @Success 200 {object} transcriptStatusResponse
// @Router /podcast/entries/{entryId}/transcript/select [post]
func (h *PodcastTranscriptHandler) Select(c echo.Context) error {
	entryID, err := parseIDParam(c, "entryId")
	if err != nil || entryID <= 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entryId"})
	}
	var req transcriptSelectRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	status, err := h.service.SelectTranscriptSource(c.Request().Context(), entryID, req.Source)
	if err != nil {
		return writeTranscriptError(c, err, entryID)
	}
	return c.JSON(http.StatusOK, toTranscriptStatusResponse(status))
}

// GetOptions godoc
// @Summary Get podcast transcript generation options
// @Description Detected cloud AI providers and local ffmpeg / whisper.cpp availability.
// @Tags podcast
// @Produce json
// @Success 200 {object} service.PodcastTranscriptOptions
// @Router /podcast/transcript/options [get]
func (h *PodcastTranscriptHandler) GetOptions(c echo.Context) error {
	opts, err := h.service.GetOptions(c.Request().Context())
	if err != nil {
		logger.Error("podcast transcript options failed", "module", "handler", "action", "options", "resource", "podcast", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "internal error"})
	}
	return c.JSON(http.StatusOK, opts)
}

// Translate godoc
// @Summary Start podcast subtitle translation
// @Description Start async subtitle translation: mode=fast uses free fast channels (or single-pass AI), mode=polished uses AI context preparation + translation + polish.
// @Tags podcast
// @Accept json
// @Produce json
// @Param entryId path int true "Entry ID"
// @Param body body service.TranscriptTranslationRequest true "Translation options"
// @Success 202 {object} transcriptTranslationJobResponse
// @Router /podcast/entries/{entryId}/transcript/translate [post]
func (h *PodcastTranscriptHandler) Translate(c echo.Context) error {
	entryID, err := parseIDParam(c, "entryId")
	if err != nil || entryID <= 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entryId"})
	}
	var req service.TranscriptTranslationRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	job, err := h.service.StartTranslation(c.Request().Context(), entryID, req)
	if err != nil {
		return writeTranscriptError(c, err, entryID)
	}
	return c.JSON(http.StatusAccepted, toTranslationJobResponse(job))
}

// CancelTranslation godoc
// @Summary Cancel running podcast subtitle translation
// @Description Cancel the processing subtitle translation job for an episode (idempotent); save=true keeps already translated segments as an incomplete saved translation for resuming.
// @Tags podcast
// @Accept json
// @Produce json
// @Param entryId path int true "Entry ID"
// @Param body body transcriptCancelTranslationRequest false "Save partial translation"
// @Success 200 {object} transcriptStatusResponse
// @Router /podcast/entries/{entryId}/transcript/translate/cancel [post]
func (h *PodcastTranscriptHandler) CancelTranslation(c echo.Context) error {
	entryID, err := parseIDParam(c, "entryId")
	if err != nil || entryID <= 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entryId"})
	}
	var req transcriptCancelTranslationRequest
	if c.Request().ContentLength > 0 {
		if err := c.Bind(&req); err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
		}
	}
	status, err := h.service.CancelTranslation(c.Request().Context(), entryID, req.Save)
	if err != nil {
		return writeTranscriptError(c, err, entryID)
	}
	return c.JSON(http.StatusOK, toTranscriptStatusResponse(status))
}
