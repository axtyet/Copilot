package handler

import (
	"encoding/base64"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"github.com/labstack/echo/v4"

	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

func safeHost(rawURL string) string {
	parsed, err := url.Parse(rawURL)
	if err != nil {
		return ""
	}
	return parsed.Host
}

const cacheMaxAge = 86400 // 1 day
const svgContentSecurityPolicy = "default-src 'none'; style-src 'unsafe-inline'; script-src 'none'; sandbox"

type ProxyHandler struct {
	proxyService service.ProxyService
	biliPlay     *service.BilibiliPlayService
}

type ProxyHandlerOption func(*ProxyHandler)

// WithBilibiliPlay 打开「用已保存 Cookie 代取 B 站播放直链」的接口。
// 没注入时接口不存在，老部署行为不变。
func WithBilibiliPlay(biliPlay *service.BilibiliPlayService) ProxyHandlerOption {
	return func(h *ProxyHandler) { h.biliPlay = biliPlay }
}

func NewProxyHandler(proxyService service.ProxyService, opts ...ProxyHandlerOption) *ProxyHandler {
	h := &ProxyHandler{
		proxyService: proxyService,
	}
	for _, opt := range opts {
		opt(h)
	}
	return h
}

func (h *ProxyHandler) RegisterRoutes(g *echo.Group) {
	g.GET("/proxy/image/:encoded", h.ProxyImage)
	if h.biliPlay != nil {
		g.POST("/video/bilibili/playurl", h.BilibiliPlayURL)
		g.POST("/video/bilibili/dash", h.BilibiliDash)
	}
}

type bilibiliPlayRequest struct {
	URL    string `json:"url"`
	FeedID int64  `json:"feedId"`
	QN     int    `json:"qn"`
}

// BilibiliPlayURL godoc
// @Summary Resolve a playable Bilibili MP4 url using the saved comment-plugin cookie
// @Description Backend-side Bilibili playurl resolution: the official iframe cannot receive our saved cookie (cross-origin), so logged-in quality needs a direct media url fetched here and played through the media proxy.
// @Tags proxy
// @Accept json
// @Produce json
// @Param body body bilibiliPlayRequest true "bilibili url and optional quality"
// @Success 200 {object} service.BilibiliPlayResult
// @Failure 400 {object} errorResponse
// @Failure 502 {object} errorResponse
// @Router /api/video/bilibili/playurl [post]
func (h *ProxyHandler) BilibiliPlayURL(c echo.Context) error {
	if h.biliPlay == nil {
		return Error(c, http.StatusNotImplemented, "bilibili play is not enabled")
	}
	var req bilibiliPlayRequest
	if err := c.Bind(&req); err != nil {
		return Error(c, http.StatusBadRequest, "invalid request body")
	}
	if strings.TrimSpace(req.URL) == "" {
		return Error(c, http.StatusBadRequest, "url is required")
	}
	result, err := h.biliPlay.Resolve(c.Request().Context(), req.FeedID, req.URL, req.QN)
	if err != nil {
		if errors.Is(err, service.ErrBilibiliBadURL) {
			return Error(c, http.StatusBadRequest, "unsupported bilibili url")
		}
		logger.Warn("bilibili playurl failed", "module", "handler", "action", "request", "resource", "bilibili", "result", "failed", "error", err)
		return Error(c, http.StatusBadGateway, "failed to resolve bilibili video")
	}
	return c.JSON(http.StatusOK, result)
}

// BilibiliDash godoc
// @Summary Resolve a Bilibili DASH manifest (real 1080P) using the saved comment-plugin cookie
// @Description Builds a single-representation on-demand MPD from Bilibili DASH streams (separate audio/video) so the player can reach 1080P, which the progressive fnval=1 url caps at 720P.
// @Tags proxy
// @Accept json
// @Produce json
// @Param body body bilibiliPlayRequest true "bilibili url and optional quality"
// @Success 200 {object} service.BilibiliDashResult
// @Failure 400 {object} errorResponse
// @Failure 502 {object} errorResponse
// @Router /api/video/bilibili/dash [post]
func (h *ProxyHandler) BilibiliDash(c echo.Context) error {
	if h.biliPlay == nil {
		return Error(c, http.StatusNotImplemented, "bilibili play is not enabled")
	}
	var req bilibiliPlayRequest
	if err := c.Bind(&req); err != nil {
		return Error(c, http.StatusBadRequest, "invalid request body")
	}
	if strings.TrimSpace(req.URL) == "" {
		return Error(c, http.StatusBadRequest, "url is required")
	}
	result, err := h.biliPlay.ResolveDash(c.Request().Context(), req.FeedID, req.URL, req.QN)
	if err != nil {
		if errors.Is(err, service.ErrBilibiliBadURL) {
			return Error(c, http.StatusBadRequest, "unsupported bilibili url")
		}
		logger.Warn("bilibili dash failed", "module", "handler", "action", "request", "resource", "bilibili", "result", "failed", "error", err)
		return Error(c, http.StatusBadGateway, "failed to resolve bilibili video")
	}
	return c.JSON(http.StatusOK, result)
}

// ProxyImage godoc
// @Summary Proxy external image
// @Description Proxies external images to avoid triggering anti-crawling mechanisms
// @Tags proxy
// @Produce octet-stream
// @Param encoded path string true "Base64 URL-safe encoded image URL"
// @Param ref query string false "Base64 URL-safe encoded article URL (used as Referer for CDN anti-hotlinking)"
// @Success 200 {file} binary
// @Failure 400 {object} errorResponse
// @Failure 502 {object} errorResponse
// @Failure 500 {object} errorResponse
// @Failure 504 {object} errorResponse
// @Router /api/proxy/image/{encoded} [get]
func (h *ProxyHandler) ProxyImage(c echo.Context) error {
	encoded := c.Param("encoded")
	if encoded == "" {
		logger.Debug("proxy image missing url", "module", "handler", "action", "request", "resource", "proxy", "result", "failed")
		return Error(c, http.StatusBadRequest, "URL is required")
	}

	// Decode Base64 URL-safe
	decoded, err := base64.URLEncoding.DecodeString(encoded)
	if err != nil {
		logger.Debug("proxy image invalid encoding", "module", "handler", "action", "request", "resource", "proxy", "result", "failed", "error", err)
		return Error(c, http.StatusBadRequest, "Invalid encoding")
	}
	imageURL := string(decoded)

	// Decode referer URL if provided (for CDN anti-hotlinking)
	var refererURL string
	if refEncoded := c.QueryParam("ref"); refEncoded != "" {
		if refDecoded, err := base64.URLEncoding.DecodeString(refEncoded); err == nil {
			refererURL = string(refDecoded)
		}
	}

	// <video>/<audio> 会带 Range 来取片段（拖动进度条），透传给上游并原样回 206。
	rangeHeader := c.Request().Header.Get("Range")
	if rangeHeader != "" {
		return h.streamMedia(c, imageURL, refererURL, rangeHeader)
	}

	// 无 Range：音视频也走流式转发（不 ReadAll 整段进内存）；图片仍走缓冲路径
	// （Content-Type 不可信时要靠完整字节嗅探 magic bytes）。
	if service.IsStreamableMediaURL(imageURL) {
		return h.streamMedia(c, imageURL, refererURL, "")
	}

	result, err := h.proxyService.FetchMedia(
		c.Request().Context(),
		imageURL,
		refererURL,
		"",
	)
	if err != nil {
		logger.Warn("proxy image fetch failed", "module", "handler", "action", "fetch", "resource", "proxy", "result", "failed", "host", safeHost(imageURL), "error", err)
		return h.handleServiceError(c, err)
	}

	logger.Debug("proxy image fetched", "module", "handler", "action", "fetch", "resource", "proxy", "result", "ok", "host", safeHost(imageURL), "content_type", strings.ToLower(result.ContentType))
	applyMediaResponseHeaders(c, result.ContentType, result.ContentRange, result.AcceptRanges)

	status := result.StatusCode
	if status != http.StatusPartialContent && status != http.StatusRequestedRangeNotSatisfiable {
		status = http.StatusOK
	}
	return c.Blob(status, result.ContentType, result.Data)
}

// applyMediaResponseHeaders 两条下发路径（缓冲的图片 / 流式的视频）共用的响应头。
// 抽出来是因为流式那条以前漏了 SVG 的 CSP —— 两条路必须设同一套头，否则同一类资源
// 走不同分支时有安全/缓存行为差异。
func applyMediaResponseHeaders(c echo.Context, contentType, contentRange, acceptRanges string) {
	header := c.Response().Header()
	header.Set("Content-Type", contentType)
	header.Set("Cache-Control", fmt.Sprintf("public, max-age=%d", cacheMaxAge))
	header.Set("X-Content-Type-Options", "nosniff")
	if acceptRanges != "" {
		header.Set("Accept-Ranges", acceptRanges)
	}
	if contentRange != "" {
		header.Set("Content-Range", contentRange)
	}
	if strings.EqualFold(contentType, "image/svg+xml") {
		header.Set("Content-Security-Policy", svgContentSecurityPolicy)
	}
}

// streamMedia 下发 Range 片段：上游吐一块就往下游写一块，不等整个响应下载完。
//
// 为什么单独一条路：FetchMedia 是「读满 → 嗅探 → 回包」，图片要靠完整字节嗅探
// Content-Type，不能合并。视频上游回 206 时直接流式转发，首包只等上游首字节。
func (h *ProxyHandler) streamMedia(c echo.Context, imageURL, refererURL, rangeHeader string) error {
	stream, err := h.proxyService.FetchMediaStream(c.Request().Context(), imageURL, refererURL, rangeHeader)
	if err != nil {
		// 必须先把错误回掉再碰任何 header：一旦 WriteHeader 过，状态码就改不了了
		// （echo 的 DefaultHTTPErrorHandler 在 Committed 之后直接 return）。
		logger.Warn("proxy media stream failed", "module", "handler", "action", "fetch", "resource", "proxy", "result", "failed", "host", safeHost(imageURL), "error", err)
		return h.handleServiceError(c, err)
	}
	defer stream.Body.Close()

	applyMediaResponseHeaders(c, stream.ContentType, stream.ContentRange, stream.AcceptRanges)
	// echo 的 c.Stream 只写状态码 + io.Copy，不设 Content-Length；206/416 少了它
	// 浏览器就只能靠分块边界猜进度。上游没给长度（-1，分块传输）时才不设。
	if stream.ContentLength >= 0 {
		c.Response().Header().Set("Content-Length", strconv.FormatInt(stream.ContentLength, 10))
	}

	// 200 / 206 / 416 都原样透传：上游判定越界回 416 时必须保持 416，
	// 不能塌成 200（塌了浏览器会当成完整文件拼接）。
	return c.Stream(stream.StatusCode, stream.ContentType, stream.Body)
}

func (h *ProxyHandler) handleServiceError(c echo.Context, err error) error {
	switch {
	case errors.Is(err, service.ErrInvalidURL):
		return Error(c, http.StatusBadRequest, "Invalid URL")
	case errors.Is(err, service.ErrInvalidProtocol):
		return Error(c, http.StatusBadRequest, "Invalid protocol")
	case errors.Is(err, service.ErrRequestTimeout):
		return Error(c, http.StatusGatewayTimeout, "Request timeout")
	case errors.Is(err, service.ErrInvalidImage):
		return Error(c, http.StatusBadGateway, "Invalid image")
	case errors.Is(err, service.ErrUpstreamRejected):
		// Upstream rejected the request, return 502 and prevent caching
		c.Response().Header().Set("Cache-Control", "no-store, no-cache, must-revalidate")
		return Error(c, http.StatusBadGateway, "Upstream rejected")
	case errors.Is(err, service.ErrRangeNotSatisfiable):
		// 畸形/多段/未知单位的 Range：我们这层直接 416，不转发上游
		return Error(c, http.StatusRequestedRangeNotSatisfiable, "Range Not Satisfiable")
	default:
		return Error(c, http.StatusInternalServerError, "Failed to fetch media")
	}
}
