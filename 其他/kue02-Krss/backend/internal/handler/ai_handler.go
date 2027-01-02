package handler

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/labstack/echo/v4"

	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

type AIHandler struct {
	service service.AIService
	// httpClient 打上游 /audio/speech 用；默认 60s 超时（见 ttsClientTimeout）。
	httpClient *http.Client
	// ttsCache 缓存已合成的音频，避免同一段文本重复计费（见 tts_cache.go）。
	ttsCache *ttsAudioCache
	// embedding 语义检索服务（issue #23：状态 / 重建 / 补全）；可空。
	embedding service.EmbeddingService
}

// Request/Response types

type summarizeRequest struct {
	EntryID       string `json:"entryId"`
	Content       string `json:"content"`
	Title         string `json:"title"`
	IsReadability bool   `json:"isReadability"`
	// Force 跳过缓存强制重新生成（正文栏顶部摘要右键「重新摘要」）。
	Force bool `json:"force,omitempty"`
}

type summarizeResponse struct {
	Summary string `json:"summary"`
	Cached  bool   `json:"cached"`
}

type translateRequest struct {
	EntryID       string `json:"entryId"`
	Content       string `json:"content"`
	Title         string `json:"title"`
	IsReadability bool   `json:"isReadability"`
}

type translateResponse struct {
	Content string `json:"content"`
	Cached  bool   `json:"cached"`
}

func NewAIHandler(service service.AIService) *AIHandler {
	return &AIHandler{
		service:    service,
		httpClient: &http.Client{Timeout: ttsClientTimeout},
		ttsCache:   newTTSAudioCache(),
	}
}

func (h *AIHandler) RegisterRoutes(g *echo.Group) {
	g.POST("/tts", h.SynthesizeSpeech)
	g.GET("/ai/embedding/status", h.EmbeddingStatus)
	g.POST("/ai/embedding/rebuild", h.EmbeddingRebuild)
	g.POST("/ai/embedding/backfill", h.EmbeddingBackfill)
	g.POST("/ai/summarize", h.Summarize)
	g.GET("/ai/summaries/:entryId", h.GetCachedSummary)
	g.POST("/ai/translate", h.Translate)
	g.POST("/ai/translate/batch", h.TranslateBatch)
	g.POST("/ai/translate/warm", h.WarmTranslate)
	g.POST("/ai/translations/batch", h.CachedTranslations)
	g.POST("/ai/briefs/warm", h.WarmEntryBriefs)
	g.POST("/ai/briefs/batch", h.CachedEntryBriefs)
	g.POST("/ai/briefs/:entryId/regenerate", h.RegenerateEntryBrief)
	g.DELETE("/ai/cache", h.ClearCache)
}

// ttsCacheStore 返回缓存实例，兼容直接用结构体字面量构造 AIHandler 的场景。
func (h *AIHandler) ttsCacheStore() *ttsAudioCache {
	if h.ttsCache == nil {
		h.ttsCache = newTTSAudioCache()
	}
	return h.ttsCache
}

const (
	// ttsMaxTextChars 单次语音合成的最大文本长度（字符数，按 rune 计）。
	ttsMaxTextChars = 4096
	// ttsDefaultFormat 请求未指定 format 时的默认音频格式。
	ttsDefaultFormat = "mp3"
	// ttsClientTimeout 打上游 /audio/speech 的客户端超时。
	ttsClientTimeout = 60 * time.Second
)

// ttsRequest 是 POST /api/tts 的请求体。voice/model/speed/format 都可选，
// 缺省时回落到 AI 配置（模型按上游 host 取默认，音色 alloy）、语速由上游默认、格式 mp3。
type ttsRequest struct {
	Text     string  `json:"text"`
	Provider string  `json:"provider"`
	Voice    string  `json:"voice"`
	Model    string  `json:"model"`
	Speed    float64 `json:"speed"`
	Format   string  `json:"format"`
}

// upstreamSpeechRequest 是发给 OpenAI 兼容 /audio/speech 上游的 JSON 体。
type upstreamSpeechRequest struct {
	Model          string  `json:"model"`
	Input          string  `json:"input"`
	Voice          string  `json:"voice"`
	Speed          float64 `json:"speed,omitempty"`
	ResponseFormat string  `json:"response_format"`
}

// ttsAudioFormats 允许的音频格式（对应上游 response_format）。
var ttsAudioFormats = map[string]struct{}{
	"mp3":  {},
	"opus": {},
	"aac":  {},
	"flac": {},
}

// SynthesizeSpeech 把文本转成语音。按上游配置选路径：
//   - Realtime API（OpenAI 官方端点或 gpt-realtime 模型）：WebSocket 收 PCM 逐段拼回，封装 WAV；
//   - 其余 OpenAI 兼容服务：打 {baseURL}/audio/speech，音频字节原样回给客户端。
//
// 成功时复制上游的 Content-Type 与字节；上游非 2xx / Realtime 错误一律映射为 502（绝不 200 空音频）。
//
// @Summary Synthesize speech
// @Description Synthesize speech: OpenAI official / gpt-realtime models use the Realtime API (returns audio/wav); other OpenAI-compatible upstreams proxy /audio/speech and stream the audio back.
// @Tags ai
// @Accept json
// @Produce audio/wav,audio/mpeg,audio/ogg,audio/aac,audio/flac,application/json
// @Param request body ttsRequest true "Speech request"
// @Success 200 {file} binary "Audio bytes"
// @Failure 400 {object} errorResponse
// @Failure 501 {object} errorResponse
// @Failure 502 {object} errorResponse
// @Router /tts [post]
func (h *AIHandler) SynthesizeSpeech(c echo.Context) error {
	var req ttsRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}

	text := strings.TrimSpace(req.Text)
	if text == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "text is required"})
	}
	if utf8.RuneCountInString(req.Text) > ttsMaxTextChars {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "text exceeds 4096 characters"})
	}

	format := strings.ToLower(strings.TrimSpace(req.Format))
	if format == "" {
		format = ttsDefaultFormat
	}
	if _, ok := ttsAudioFormats[format]; !ok && format != "wav" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "unsupported format, want one of mp3/opus/aac/flac"})
	}

	ctx := c.Request().Context()
	cfg, err := h.service.GetTTSConfig(ctx, strings.TrimSpace(req.Provider))
	if err != nil {
		logger.Warn("tts config resolution failed", "module", "handler", "action", "synthesize", "resource", "ai", "result", "failed", "error", err)
		return c.JSON(http.StatusNotImplemented, errorResponse{Error: "text-to-speech is not configured: " + err.Error()})
	}
	if strings.TrimSpace(cfg.BaseURL) == "" || strings.TrimSpace(cfg.APIKey) == "" {
		return c.JSON(http.StatusNotImplemented, errorResponse{Error: "text-to-speech is not configured: AI provider base URL or API key is missing"})
	}

	model := strings.TrimSpace(req.Model)
	if model == "" {
		model = cfg.Model
	}
	voice := strings.TrimSpace(req.Voice)
	if voice == "" {
		voice = cfg.Voice
	}

	useRealtime, upstreamModel := service.RouteTTS(cfg.BaseURL, model)
	if useRealtime {
		// Realtime 只输出 PCM，后端封装 WAV；请求 format 在此路径忽略（wav 仅在 Realtime 路径放行）。
		voice = strings.ToLower(strings.TrimSpace(voice))
		if voice == "" {
			voice = service.DefaultTTSVoice
		}
		if !service.IsRealtimeVoice(voice) {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "unsupported voice for OpenAI Realtime API, want one of " + strings.Join(service.RealtimeVoices, "/")})
		}
		if err := validateRealtimeSpeed(req.Speed); err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
		}
		format = "wav"
	} else if format == "wav" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "unsupported format, want one of mp3/opus/aac/flac"})
	}

	cache := h.ttsCacheStore()
	cacheKey := ttsCacheKey(cfg.BaseURL, upstreamModel, voice, format, req.Speed, text)
	if audio, cachedType, ok := cache.get(cacheKey); ok {
		c.Response().Header().Set("X-TTS-Cached", "true")
		return c.Blob(http.StatusOK, cachedType, audio)
	}

	if useRealtime {
		audio, err := synthesizeRealtime(ctx, cfg, upstreamModel, voice, text, req.Speed)
		if err != nil {
			logger.Warn("tts realtime synthesis failed", "module", "handler", "action", "synthesize", "resource", "ai", "result", "failed", "error", err)
			return c.JSON(http.StatusBadGateway, errorResponse{Error: "text-to-speech upstream error: " + err.Error()})
		}
		cache.put(cacheKey, audio, "audio/wav")
		c.Response().Header().Set("X-TTS-Cached", "false")
		return c.Blob(http.StatusOK, "audio/wav", audio)
	}

	bodyBytes, err := json.Marshal(upstreamSpeechRequest{
		Model:          upstreamModel,
		Input:          text,
		Voice:          voice,
		Speed:          req.Speed,
		ResponseFormat: format,
	})
	if err != nil {
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to encode upstream request"})
	}

	endpoint := strings.TrimRight(cfg.BaseURL, "/") + "/audio/speech"
	httpReq, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(bodyBytes))
	if err != nil {
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "failed to build upstream request"})
	}
	httpReq.Header.Set("Authorization", "Bearer "+cfg.APIKey)
	httpReq.Header.Set("Content-Type", "application/json")

	client := h.httpClient
	if client == nil {
		client = &http.Client{Timeout: ttsClientTimeout}
	}
	resp, err := client.Do(httpReq)
	if err != nil {
		logger.Warn("tts upstream request failed", "module", "handler", "action", "synthesize", "resource", "ai", "result", "failed", "error", err)
		return c.JSON(http.StatusBadGateway, errorResponse{Error: "text-to-speech upstream request failed: " + err.Error()})
	}
	defer resp.Body.Close()

	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		snippet, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
		msg := strings.TrimSpace(string(snippet))
		if msg == "" {
			msg = http.StatusText(resp.StatusCode)
		}
		logger.Warn("tts upstream error", "module", "handler", "action", "synthesize", "resource", "ai", "result", "failed", "status", resp.StatusCode, "error", msg)
		return c.JSON(http.StatusBadGateway, errorResponse{Error: fmt.Sprintf("text-to-speech upstream error (%d): %s", resp.StatusCode, msg)})
	}

	audio, err := io.ReadAll(resp.Body)
	if err != nil {
		logger.Warn("tts upstream body read failed", "module", "handler", "action", "synthesize", "resource", "ai", "result", "failed", "error", err)
		return c.JSON(http.StatusBadGateway, errorResponse{Error: "failed to read upstream audio: " + err.Error()})
	}
	if len(audio) == 0 {
		return c.JSON(http.StatusBadGateway, errorResponse{Error: "text-to-speech upstream returned empty audio"})
	}

	contentType := strings.TrimSpace(resp.Header.Get("Content-Type"))
	if contentType == "" {
		contentType = "audio/mpeg"
	}
	cache.put(cacheKey, audio, contentType)
	c.Response().Header().Set("X-TTS-Cached", "false")
	return c.Blob(http.StatusOK, contentType, audio)
}

// GetCachedSummary 只读地取某条目已缓存的 AI 摘要（绝不触发生成）。
//
// 正文页退出再进入时，前端用它把「上次已经摘要过」的状态恢复成已选中，
// 而不是显示成未摘要。没有缓存时返回 204，前端按「无摘要」处理。
//
// @Summary Get cached AI summary
// @Description Return the cached AI summary for an entry without triggering generation. 204 when not cached.
// @Tags ai
// @Produce json
// @Param entryId path string true "Entry ID"
// @Param isReadability query bool false "Whether the summary is for readability content"
// @Success 200 {object} summarizeResponse "Cached summary"
// @Success 204 "No cached summary"
// @Failure 400 {object} errorResponse
// @Failure 500 {object} errorResponse
// @Router /ai/summaries/{entryId} [get]
func (h *AIHandler) GetCachedSummary(c echo.Context) error {
	entryID, err := strconv.ParseInt(c.Param("entryId"), 10, 64)
	if err != nil || entryID <= 0 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entry ID"})
	}

	isReadability := false
	if raw := c.QueryParam("isReadability"); raw != "" {
		parsed, parseErr := strconv.ParseBool(raw)
		if parseErr != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid isReadability"})
		}
		isReadability = parsed
	}

	cached, err := h.service.GetCachedSummary(c.Request().Context(), entryID, isReadability)
	if err != nil {
		logger.Warn("get cached summary failed", "module", "handler", "action", "request", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}
	if cached == nil || strings.TrimSpace(cached.Summary) == "" {
		return c.NoContent(http.StatusNoContent)
	}
	return c.JSON(http.StatusOK, summarizeResponse{Summary: cached.Summary, Cached: true})
}

// WarmTranslate 预载专用：把译文算出来落缓存，**立刻**返回，不占客户端连接（50-1）。
// 预载原先直接打流式接口，一条预载 = 一条长连接；浏览器同源 HTTP/1.1 只有 6 条并发，
// 预载并发 3 + 正文 1 + 批次 1 就顶满，设置页和其他条目全被堵住（实测第 6 条时
// /api/settings/ai 卡 45.6 秒）。这个接口把「算」和「等」拆开：客户端发起即结束。
//
// 202 表示已起后台任务；200 + cached 表示本来就翻好了。
// @Summary Warm translation cache
// @Description Start translating an entry in the background so a later open hits the cache. Returns immediately.
// @Tags ai
// @Accept json
// @Produce json
// @Param request body translateRequest true "Warm request"
// @Success 200 {object} translateResponse "Already cached"
// @Success 202 {object} translateResponse "Warming started"
// @Failure 400 {object} errorResponse
// @Failure 500 {object} errorResponse
// @Router /ai/translate/warm [post]
func (h *AIHandler) WarmTranslate(c echo.Context) error {
	var req translateRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	if req.Content == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "content is required"})
	}
	entryID, err := strconv.ParseInt(req.EntryID, 10, 64)
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entry ID"})
	}

	alreadyCached, err := h.service.WarmTranslation(c.Request().Context(), entryID, req.Content, req.Title, req.IsReadability)
	if err != nil {
		logger.Warn("ai warm translate request failed", "module", "handler", "action", "request", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}
	if alreadyCached {
		return c.JSON(http.StatusOK, translateResponse{Cached: true})
	}
	return c.JSON(http.StatusAccepted, translateResponse{Cached: false})
}

// Summarize generates an AI summary of the content.
// @Summary Generate AI summary
// @Description Generate an AI summary of the article content. Returns cached result if available, otherwise streams the response.
// @Tags ai
// @Accept json
// @Produce json
// @Produce text/event-stream
// @Param request body summarizeRequest true "Summarize request"
// @Success 200 {object} summarizeResponse "Cached summary"
// @Failure 400 {object} errorResponse
// @Failure 500 {object} errorResponse
// @Router /ai/summarize [post]
func (h *AIHandler) Summarize(c echo.Context) error {
	var req summarizeRequest
	if err := c.Bind(&req); err != nil {
		logger.Debug("ai summarize invalid request", "module", "handler", "action", "request", "resource", "ai", "result", "failed", "error", err)
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}

	if req.Content == "" {
		logger.Debug("ai summarize missing content", "module", "handler", "action", "request", "resource", "ai", "result", "failed")
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "content is required"})
	}

	// Parse entry ID
	entryID, err := strconv.ParseInt(req.EntryID, 10, 64)
	if err != nil {
		logger.Debug("ai summarize invalid entry id", "module", "handler", "action", "request", "resource", "ai", "result", "failed", "entry_id", req.EntryID)
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entry ID"})
	}

	ctx := c.Request().Context()

	// Check cache first（force 时跳过缓存，走重新生成；完成后 SaveSummary 覆盖旧缓存）
	if !req.Force {
		cached, err := h.service.GetCachedSummary(ctx, entryID, req.IsReadability)
		if err != nil {
			logger.Warn("ai summarize cache lookup failed", "module", "handler", "action", "fetch", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
		}
		if cached != nil {
			logger.Info("ai summarize cache hit", "module", "handler", "action", "fetch", "resource", "ai", "result", "ok", "entry_id", entryID, "cache", "hit")
			return c.JSON(http.StatusOK, summarizeResponse{
				Summary: cached.Summary,
				Cached:  true,
			})
		}
	}

	// Generate summary with streaming
	textCh, errCh, err := h.service.Summarize(ctx, entryID, req.Content, req.Title, req.IsReadability)
	if err != nil {
		// 未配置模型 / 模型起不来 / 摘要场景选了本地规则模式：用本地基础摘要兜底（不依赖任何模型）。
		startErr := err
		if local, localErr := h.service.SummarizeLocal(ctx, entryID, req.Content, req.Title, req.IsReadability); localErr == nil && strings.TrimSpace(local) != "" {
			logger.Info("ai summarize fallback to local", "module", "handler", "action", "fetch", "resource", "ai", "result", "degraded", "entry_id", entryID, "reason", err.Error())
			return c.JSON(http.StatusOK, summarizeResponse{Summary: local, Cached: false})
		} else if localErr != nil {
			logger.Warn("local summarize fallback failed", "module", "handler", "action", "fetch", "resource", "ai", "result", "failed", "entry_id", entryID, "error", localErr)
			// 本地兜底失败时把真实原因返回给前端，而不是只回「场景配置为本地模式、不调模型」。
			startErr = fmt.Errorf("local summary failed: %w", localErr)
		}
		logger.Error("ai summarize start failed", "module", "handler", "action", "fetch", "resource", "ai", "result", "failed", "entry_id", entryID, "error", startErr)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: startErr.Error()})
	}

	logger.Info("ai summarize started", "module", "handler", "action", "fetch", "resource", "ai", "result", "ok", "entry_id", entryID)

	// Set headers for SSE
	c.Response().Header().Set("Content-Type", "text/event-stream")
	c.Response().Header().Set("Cache-Control", "no-cache")
	c.Response().Header().Set("Connection", "keep-alive")
	c.Response().WriteHeader(http.StatusOK)

	var fullText strings.Builder

	// Stream the response
	for {
		select {
		case text, ok := <-textCh:
			if !ok {
				// Channel closed, check for errors
				select {
				case err := <-errCh:
					if err != nil {
						// 流在出字前就失败：用本地基础摘要兜底，已建立 SSE 连接就直接把兜底文本当流写回。
						if fullText.Len() == 0 {
							if local, localErr := h.service.SummarizeLocal(ctx, entryID, req.Content, req.Title, req.IsReadability); localErr == nil && strings.TrimSpace(local) != "" {
								logger.Info("ai summarize stream fallback to local", "module", "handler", "action", "fetch", "resource", "ai", "result", "degraded", "entry_id", entryID, "reason", err.Error())
								if _, writeErr := c.Response().Write([]byte(local)); writeErr != nil {
									return nil
								}
								c.Response().Flush()
								return nil
							} else if localErr != nil {
								logger.Warn("local summarize stream fallback failed", "module", "handler", "action", "fetch", "resource", "ai", "result", "failed", "entry_id", entryID, "error", localErr)
							}
						}
						logger.Error("ai summarize stream error", "module", "handler", "action", "fetch", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
						if statusErr := h.service.FinishSummary(context.Background(), entryID, req.IsReadability, err.Error()); statusErr != nil {
							logger.Warn("ai summarize status finish failed", "module", "handler", "action", "summarize", "resource", "ai", "result", "failed", "entry_id", entryID, "error", statusErr)
						}
						// Write error to stream
						fmt.Fprintf(c.Response(), "event: error\ndata: %s\n\n", err.Error())
						c.Response().Flush()
						return nil
					}

				default:
				}

				// Save to cache if we got content
				if fullText.Len() > 0 {
					if err := h.service.SaveSummary(ctx, entryID, req.IsReadability, fullText.String()); err != nil {
						logger.Warn("ai summarize cache save failed", "module", "handler", "action", "save", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
					} else {
						logger.Info("ai summarize cached", "module", "handler", "action", "save", "resource", "ai", "result", "ok", "entry_id", entryID)
					}
					if statusErr := h.service.FinishSummary(context.Background(), entryID, req.IsReadability, ""); statusErr != nil {
						logger.Warn("ai summarize status finish failed", "module", "handler", "action", "summarize", "resource", "ai", "result", "failed", "entry_id", entryID, "error", statusErr)
					}
				}

				logger.Info("ai summarize completed", "module", "handler", "action", "fetch", "resource", "ai", "result", "ok", "entry_id", entryID)
				return nil
			}

			fullText.WriteString(text)

			// Write chunk to stream (plain text, not SSE format for simpler client handling)
			if _, err := c.Response().Write([]byte(text)); err != nil {
				return nil
			}
			c.Response().Flush()

		case <-ctx.Done():
			logger.Warn("ai summarize cancelled", "module", "handler", "action", "fetch", "resource", "ai", "result", "cancelled", "entry_id", entryID)
			if statusErr := h.service.FinishSummary(context.Background(), entryID, req.IsReadability, "已取消"); statusErr != nil {
				logger.Warn("ai summarize status finish failed", "module", "handler", "action", "summarize", "resource", "ai", "result", "failed", "entry_id", entryID, "error", statusErr)
			}
			return nil
		}
	}
}

// translateInitEvent represents the initial event with all original blocks.
type translateInitEvent struct {
	Blocks []translateBlockData `json:"blocks"`
}

type translateBlockData struct {
	Index         int    `json:"index"`
	HTML          string `json:"html"`
	NeedTranslate bool   `json:"needTranslate"`
}

// translateBlockEvent represents an SSE event for translated block.
type translateBlockEvent struct {
	Index int    `json:"index"`
	HTML  string `json:"html"`
	// Fallback：这一段是免费通道失败后由模型兜底译出的
	Fallback bool `json:"fallback,omitempty"`
}

// translateDoneEvent represents the completion of translation.
type translateDoneEvent struct {
	Done bool `json:"done"`
}

// translateErrorEvent represents an error during translation.
type translateErrorEvent struct {
	Error string `json:"error"`
}

// Translate generates an AI translation of the content.
// @Summary Generate AI translation
// @Description Translate article content. Returns cached result if available, otherwise streams block translations via SSE.
// @Tags ai
// @Accept json
// @Produce json
// @Produce text/event-stream
// @Param request body translateRequest true "Translate request"
// @Success 200 {object} translateResponse
// @Failure 400 {object} errorResponse
// @Failure 500 {object} errorResponse
// @Router /ai/translate [post]
func (h *AIHandler) Translate(c echo.Context) error {
	var req translateRequest
	if err := c.Bind(&req); err != nil {
		logger.Debug("ai translate invalid request", "module", "handler", "action", "request", "resource", "ai", "result", "failed", "error", err)
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}

	if req.Content == "" {
		logger.Debug("ai translate missing content", "module", "handler", "action", "request", "resource", "ai", "result", "failed")
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "content is required"})
	}

	// Parse entry ID
	entryID, err := strconv.ParseInt(req.EntryID, 10, 64)
	if err != nil {
		logger.Debug("ai translate invalid entry id", "module", "handler", "action", "request", "resource", "ai", "result", "failed", "entry_id", req.EntryID)
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entry ID"})
	}

	ctx := c.Request().Context()

	// Check cache first
	cached, err := h.service.GetCachedTranslation(ctx, entryID, req.IsReadability)
	if err != nil {
		logger.Warn("ai translate cache lookup failed", "module", "handler", "action", "fetch", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
	}
	if cached != nil {
		logger.Info("ai translate cache hit", "module", "handler", "action", "fetch", "resource", "ai", "result", "ok", "entry_id", entryID, "cache", "hit")
		return c.JSON(http.StatusOK, translateResponse{
			Content: cached.Content,
			Cached:  true,
		})
	}

	// Start block translation
	blockInfos, resultCh, errCh, err := h.service.TranslateBlocks(ctx, entryID, req.Content, req.Title, req.IsReadability)
	if err != nil {
		logger.Error("ai translate start failed", "module", "handler", "action", "fetch", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}

	logger.Info("ai translate started", "module", "handler", "action", "fetch", "resource", "ai", "result", "ok", "entry_id", entryID)

	// Set headers for SSE
	c.Response().Header().Set("Content-Type", "text/event-stream")
	c.Response().Header().Set("Cache-Control", "no-cache")
	c.Response().Header().Set("Connection", "keep-alive")
	c.Response().WriteHeader(http.StatusOK)

	// Send init event with all original blocks
	initBlocks := make([]translateBlockData, len(blockInfos))
	for i, b := range blockInfos {
		initBlocks[i] = translateBlockData{
			Index:         b.Index,
			HTML:          b.HTML,
			NeedTranslate: b.NeedTranslate,
		}
	}
	initEvent := translateInitEvent{Blocks: initBlocks}
	initData, _ := json.Marshal(initEvent)
	fmt.Fprintf(c.Response(), "data: %s\n\n", initData)
	c.Response().Flush()

	// Stream the translation results
	for {
		select {
		case result, ok := <-resultCh:
			if !ok {
				// Channel closed, send done event
				doneEvent := translateDoneEvent{Done: true}
				data, _ := json.Marshal(doneEvent)
				fmt.Fprintf(c.Response(), "data: %s\n\n", data)
				c.Response().Flush()
				logger.Info("ai translate completed", "module", "handler", "action", "fetch", "resource", "ai", "result", "ok", "entry_id", entryID)
				return nil
			}

			// Send translated block result
			event := translateBlockEvent{Index: result.Index, HTML: result.HTML, Fallback: result.Fallback}
			data, _ := json.Marshal(event)
			fmt.Fprintf(c.Response(), "data: %s\n\n", data)
			c.Response().Flush()

		case err := <-errCh:
			if err != nil {
				logger.Error("ai translate stream error", "module", "handler", "action", "fetch", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
				errorEvent := translateErrorEvent{Error: err.Error()}
				data, _ := json.Marshal(errorEvent)
				fmt.Fprintf(c.Response(), "data: %s\n\n", data)
				c.Response().Flush()
				// Continue to receive remaining results
			}

		case <-ctx.Done():
			logger.Warn("ai translate cancelled", "module", "handler", "action", "fetch", "resource", "ai", "result", "cancelled", "entry_id", entryID)
			return nil
		}
	}
}

// batchTranslateRequest represents the request body for batch translation.
type batchTranslateRequest struct {
	Articles []struct {
		ID      string `json:"id"`
		Title   string `json:"title"`
		Summary string `json:"summary"`
	} `json:"articles"`
}

// TranslateBatch translates multiple articles' titles and summaries.
// @Summary Batch translate articles
// @Description Translate multiple articles' titles and summaries. Returns NDJSON stream.
// @Tags ai
// @Accept json
// @Produce application/x-ndjson
// @Param request body batchTranslateRequest true "Batch translate request"
// @Success 200 {object} service.BatchTranslateResult
// @Failure 400 {object} errorResponse
// @Failure 500 {object} errorResponse
// @Router /ai/translate/batch [post]
func (h *AIHandler) TranslateBatch(c echo.Context) error {
	var req batchTranslateRequest
	if err := c.Bind(&req); err != nil {
		logger.Debug("ai batch translate invalid request", "module", "handler", "action", "request", "resource", "ai", "result", "failed", "error", err)
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}

	if len(req.Articles) == 0 {
		logger.Debug("ai batch translate missing articles", "module", "handler", "action", "request", "resource", "ai", "result", "failed")
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "articles is required"})
	}

	// Limit batch size
	if len(req.Articles) > 100 {
		logger.Debug("ai batch translate too many articles", "module", "handler", "action", "request", "resource", "ai", "result", "failed", "count", len(req.Articles))
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "maximum 100 articles per batch"})
	}

	ctx := c.Request().Context()

	// Convert to service input
	articles := make([]service.BatchArticleInput, len(req.Articles))
	for i, a := range req.Articles {
		articles[i] = service.BatchArticleInput{
			ID:      a.ID,
			Title:   a.Title,
			Summary: a.Summary,
		}
	}

	// Start batch translation
	resultCh, errCh, err := h.service.TranslateBatch(ctx, articles)
	if err != nil {
		logger.Error("ai batch translate start failed", "module", "handler", "action", "fetch", "resource", "ai", "result", "failed", "count", len(articles), "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}

	logger.Info("ai batch translate started", "module", "handler", "action", "fetch", "resource", "ai", "result", "ok", "count", len(articles))

	// Set headers for NDJSON streaming
	c.Response().Header().Set("Content-Type", "application/x-ndjson")
	c.Response().Header().Set("Cache-Control", "no-cache")
	c.Response().Header().Set("Connection", "keep-alive")
	c.Response().WriteHeader(http.StatusOK)

	// Stream the results
	for {
		select {
		case result, ok := <-resultCh:
			if !ok {
				// Channel closed, done
				logger.Info("ai batch translate completed", "module", "handler", "action", "fetch", "resource", "ai", "result", "ok", "count", len(articles))
				return nil
			}

			// Send result as NDJSON
			data, _ := json.Marshal(result)
			c.Response().Write(data)
			c.Response().Write([]byte("\n"))
			c.Response().Flush()

		case err := <-errCh:
			if err != nil {
				logger.Error("ai batch translate stream error", "module", "handler", "action", "fetch", "resource", "ai", "result", "failed", "error", err)
				// Continue to receive remaining results
			}

		case <-ctx.Done():
			logger.Warn("ai batch translate cancelled", "module", "handler", "action", "fetch", "resource", "ai", "result", "cancelled", "count", len(articles))
			return nil
		}
	}
}

// batchEntryBriefRequest 一句话摘要的批量请求（warm / batch 共用）。
type batchEntryBriefRequest struct {
	EntryIDs []string `json:"entryIds"`
}

// batchEntryBriefItem 单条一句话摘要（状态 + 文本 + 所用模型）。
type batchEntryBriefItem struct {
	Brief    string `json:"brief,omitempty"`
	Status   string `json:"status"`
	Error    string `json:"error,omitempty"`
	Provider string `json:"provider,omitempty"`
	Model    string `json:"model,omitempty"`
}

type batchEntryBriefResponse struct {
	Briefs   map[string]batchEntryBriefItem `json:"briefs"`
	Language string                         `json:"language"`
}

type briefWarmResponse struct {
	Queued int `json:"queued"`
}

// parseEntryBriefIDs 解析字符串 id 列表：坏 id 跳过，最多 200 条（与仓储批量上限一致）。
func parseEntryBriefIDs(raw []string) []int64 {
	ids := make([]int64, 0, len(raw))
	for _, item := range raw {
		entryID, err := strconv.ParseInt(item, 10, 64)
		if err != nil {
			continue
		}
		ids = append(ids, entryID)
		if len(ids) >= 200 {
			break
		}
	}
	return ids
}

// WarmEntryBriefs 为列表里的条目按需生成一句话摘要（202：后台跑，结果轮询 batch 取）。
// @Summary Warm entry one-sentence briefs
// @Description Start background generation of one-sentence briefs for the given entries. Already-ready or in-flight entries are skipped.
// @Tags ai
// @Accept json
// @Produce json
// @Param request body batchEntryBriefRequest true "Entry IDs"
// @Success 202 {object} briefWarmResponse
// @Failure 400 {object} errorResponse
// @Router /ai/briefs/warm [post]
func (h *AIHandler) WarmEntryBriefs(c echo.Context) error {
	var req batchEntryBriefRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	if len(req.EntryIDs) == 0 {
		return c.JSON(http.StatusAccepted, briefWarmResponse{Queued: 0})
	}
	if len(req.EntryIDs) > 200 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "maximum 200 entries per request"})
	}
	ctx := c.Request().Context()
	ids := parseEntryBriefIDs(req.EntryIDs)
	queued := 0
	for _, id := range ids {
		alreadyReady, err := h.service.WarmEntryBrief(ctx, id)
		if err != nil {
			logger.Warn("ai entry brief warm failed", "module", "handler", "action", "brief", "resource", "ai", "result", "failed", "entry_id", id, "error", err)
			continue
		}
		if !alreadyReady {
			queued++
		}
	}
	return c.JSON(http.StatusAccepted, briefWarmResponse{Queued: queued})
}

// CachedEntryBriefs 批量读已缓存的一句话摘要与生成状态（只读，绝不触发生成）。
// @Summary Batch read entry one-sentence briefs
// @Description Read cached one-sentence briefs and their statuses for many entries. Read-only: never triggers generation.
// @Tags ai
// @Accept json
// @Produce json
// @Param request body batchEntryBriefRequest true "Entry IDs"
// @Success 200 {object} batchEntryBriefResponse
// @Failure 400 {object} errorResponse
// @Router /ai/briefs/batch [post]
func (h *AIHandler) CachedEntryBriefs(c echo.Context) error {
	var req batchEntryBriefRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	ctx := c.Request().Context()
	language := h.service.GetSummaryLanguage(ctx)
	if len(req.EntryIDs) == 0 {
		return c.JSON(http.StatusOK, batchEntryBriefResponse{Briefs: map[string]batchEntryBriefItem{}, Language: language})
	}
	if len(req.EntryIDs) > 200 {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "maximum 200 entries per request"})
	}
	ids := parseEntryBriefIDs(req.EntryIDs)
	briefs, err := h.service.GetEntryBriefs(ctx, ids)
	if err != nil {
		logger.Error("ai entry briefs lookup failed", "module", "handler", "action", "brief", "resource", "ai", "result", "failed", "count", len(ids), "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}
	items := make(map[string]batchEntryBriefItem, len(briefs))
	for entryID, b := range briefs {
		items[strconv.FormatInt(entryID, 10)] = batchEntryBriefItem{
			Brief: b.Brief, Status: b.Status, Error: b.Error, Provider: b.Provider, Model: b.Model,
		}
	}
	return c.JSON(http.StatusOK, batchEntryBriefResponse{Briefs: items, Language: language})
}

// RegenerateEntryBrief 清掉该条的一句话摘要缓存并重新生成。
// @Summary Regenerate entry one-sentence brief
// @Description Clear the cached brief for one entry and queue a fresh generation.
// @Tags ai
// @Produce json
// @Param entryId path string true "Entry ID"
// @Success 202 {object} briefWarmResponse
// @Failure 400 {object} errorResponse
// @Failure 500 {object} errorResponse
// @Router /ai/briefs/{entryId}/regenerate [post]
func (h *AIHandler) RegenerateEntryBrief(c echo.Context) error {
	entryID, err := strconv.ParseInt(c.Param("entryId"), 10, 64)
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid entry ID"})
	}
	queued, err := h.service.RegenerateEntryBrief(c.Request().Context(), entryID)
	if err != nil {
		logger.Warn("ai entry brief regenerate failed", "module", "handler", "action", "brief", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}
	return c.JSON(http.StatusAccepted, briefWarmResponse{Queued: boolToInt(queued)})
}

func boolToInt(v bool) int {
	if v {
		return 1
	}
	return 0
}

type clearCacheResponse struct {
	Summaries        int64 `json:"summaries"`
	EntryBriefs      int64 `json:"entryBriefs"`
	Translations     int64 `json:"translations"`
	ListTranslations int64 `json:"listTranslations"`
}

// batchCachedTranslationItem 单条缓存译文（响应体里的 value）
type batchCachedTranslationItem struct {
	Content string `json:"content"`
}

// batchCachedTranslationStatus 单条翻译状态（列表展示「翻译中 / 已完成 / 失败」用）。
type batchCachedTranslationStatus struct {
	Status   string `json:"status"`
	Error    string `json:"error,omitempty"`
	Service  string `json:"service,omitempty"`
	Provider string `json:"provider,omitempty"`
	Model    string `json:"model,omitempty"`
}

// batchCachedSummaryStatus 单条 AI 摘要状态（列表展示「摘要中 / 已完成 / 失败」+ 所用模型）。
type batchCachedSummaryStatus struct {
	Status   string `json:"status"`
	Error    string `json:"error,omitempty"`
	Provider string `json:"provider,omitempty"`
	Model    string `json:"model,omitempty"`
}

type batchCachedTranslationResponse struct {
	// Translations 只含**已翻好**的条目；没缓存的条目不出现在这里（前端按原文处理）
	Translations map[string]batchCachedTranslationItem `json:"translations"`
	// Language 后端实际用的目标语言（= ai.summary_language），前端用来对齐缓存键
	Language string `json:"language"`
	// Statuses 逐条翻译状态（translating/done/failed + 失败原因），供列表显示
	// 「翻译中 / 已完成 / 失败」并在失败时悬浮看原因。只含有状态行的条目（子集 OK）。
	Statuses map[string]batchCachedTranslationStatus `json:"statuses,omitempty"`
	// SummaryStatuses 逐条 AI 摘要状态；供列表显示摘要徽章与所用模型提供商。
	SummaryStatuses map[string]batchCachedSummaryStatus `json:"summaryStatuses,omitempty"`
}

type batchCachedTranslationRequest struct {
	EntryIDs      []string `json:"entryIds"`
	IsReadability bool     `json:"isReadability"`
}

// CachedTranslations 批量读**已缓存**的整篇译文（54-1）。
//
// 存在的理由：社交视图 / 通知视图要在列表里直接显示译文，而列表里绝不能开
// `/ai/translate` 那条 SSE（长连接，同源 HTTP/1.1 只有 6 条并发，先把设置页
// 和别的条目堵死 —— 见 §2.50 实测第 6 条卡 45.6s）。译文本来就已经被滚动预载
// `POST /ai/translate/warm` 算好落库了，这里只是把结果批量取出来。
//
// 只读语义：不触发生成、不写库；没缓存的条目直接不返回，不报错。
// 同时带回逐条翻译状态（statuses），供列表显示「翻译中 / 已完成 / 失败」。
// @Summary Batch read cached translations
// @Description Read already-cached full-content translations for many entries, plus per-entry translation statuses. Read-only: never triggers translation.
// @Tags ai
// @Accept json
// @Produce json
// @Param request body batchCachedTranslationRequest true "Batch cached translation request"
// @Success 200 {object} batchCachedTranslationResponse
// @Failure 400 {object} errorResponse
// @Router /ai/translations/batch [post]
func (h *AIHandler) CachedTranslations(c echo.Context) error {
	var req batchCachedTranslationRequest
	if err := c.Bind(&req); err != nil {
		logger.Debug("ai cached translations invalid request", "module", "handler", "action", "request", "resource", "ai", "result", "failed", "error", err)
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	if len(req.EntryIDs) == 0 {
		// 空列表不是错误：列表刚打开、还没有可见行时前端就会打这一发
		return c.JSON(http.StatusOK, batchCachedTranslationResponse{
			Translations: map[string]batchCachedTranslationItem{},
			Language:     h.service.GetSummaryLanguage(c.Request().Context()),
		})
	}
	// 上限与 repository 侧一致（200）：列表一屏远达不到，多传说明调用方算错了
	if len(req.EntryIDs) > 200 {
		logger.Debug("ai cached translations too many ids", "module", "handler", "action", "request", "resource", "ai", "result", "failed", "count", len(req.EntryIDs))
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "maximum 200 entries per request"})
	}

	ids := make([]int64, 0, len(req.EntryIDs))
	for _, raw := range req.EntryIDs {
		entryID, err := strconv.ParseInt(raw, 10, 64)
		if err != nil {
			// 单个坏 id 不整单失败：跳过它，其余照常
			continue
		}
		ids = append(ids, entryID)
	}

	ctx := c.Request().Context()
	cached, err := h.service.GetCachedTranslations(ctx, ids, req.IsReadability)
	if err != nil {
		logger.Error("ai cached translations lookup failed", "module", "handler", "action", "fetch", "resource", "ai", "result", "failed", "count", len(ids), "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}

	translations := make(map[string]batchCachedTranslationItem, len(cached))
	for entryID, content := range cached {
		translations[strconv.FormatInt(entryID, 10)] = batchCachedTranslationItem{Content: content}
	}

	// 逐条状态：只是读侧辅助信息，取不到不影响译文本身（记日志、返回空 statuses）。
	statuses := make(map[string]batchCachedTranslationStatus)
	if statusMap, statusErr := h.service.GetTranslationStatuses(ctx, ids, req.IsReadability); statusErr != nil {
		logger.Warn("ai cached translations status lookup failed", "module", "handler", "action", "fetch", "resource", "ai", "result", "failed", "count", len(ids), "error", statusErr)
	} else {
		for entryID, st := range statusMap {
			statuses[strconv.FormatInt(entryID, 10)] = batchCachedTranslationStatus{Status: st.Status, Error: st.Error, Service: st.Service, Provider: st.Provider, Model: st.Model}
		}
	}

	// 摘要状态：列表卡片也要显示「摘要中 / 已完成 / 失败」徽章与所用模型。
	summaryStatuses := make(map[string]batchCachedSummaryStatus)
	if summaryMap, summaryErr := h.service.GetSummaryStatuses(ctx, ids, req.IsReadability); summaryErr != nil {
		logger.Warn("ai cached summaries status lookup failed", "module", "handler", "action", "fetch", "resource", "ai", "result", "failed", "count", len(ids), "error", summaryErr)
	} else {
		for entryID, st := range summaryMap {
			summaryStatuses[strconv.FormatInt(entryID, 10)] = batchCachedSummaryStatus{Status: st.Status, Error: st.Error, Provider: st.Provider, Model: st.Model}
		}
	}

	logger.Debug("ai cached translations served", "module", "handler", "action", "fetch", "resource", "ai", "result", "ok", "requested", len(ids), "hit", len(translations))

	return c.JSON(http.StatusOK, batchCachedTranslationResponse{
		Translations:    translations,
		Language:        h.service.GetSummaryLanguage(ctx),
		Statuses:        statuses,
		SummaryStatuses: summaryStatuses,
	})
}

// ClearCache deletes all AI cache data.
// @Summary Clear AI cache
// @Description Delete all AI-generated summaries and translations cache.
// @Tags ai
// @Produce json
// @Success 200 {object} clearCacheResponse
// @Failure 500 {object} errorResponse
// @Router /ai/cache [delete]
func (h *AIHandler) ClearCache(c echo.Context) error {
	ctx := c.Request().Context()

	summaries, translations, listTranslations, err := h.service.ClearAllCache(ctx)
	if err != nil {
		logger.Error("ai cache clear failed", "module", "handler", "action", "clear", "resource", "ai", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}
	entryBriefs, err := h.service.ClearAllBriefs(ctx)
	if err != nil {
		logger.Error("ai entry brief clear failed", "module", "handler", "action", "clear", "resource", "ai", "result", "failed", "error", err)
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
	}

	logger.Info("ai cache cleared", "module", "handler", "action", "clear", "resource", "ai", "result", "ok", "summaries", summaries, "entry_briefs", entryBriefs, "translations", translations, "list_translations", listTranslations)
	return c.JSON(http.StatusOK, clearCacheResponse{
		Summaries:        summaries,
		EntryBriefs:      entryBriefs,
		Translations:     translations,
		ListTranslations: listTranslations,
	})
}
