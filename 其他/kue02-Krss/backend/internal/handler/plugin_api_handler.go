package handler

import (
	"context"
	"errors"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/plugin"
	"github.com/labstack/echo/v4"
	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

// 通用需鉴权 API 路由 handler：不包含任何具体插件特判。
// 由静态资源兜底路由最先调用（GET/HEAD 在公开路由之后，非 GET 只走它）：
// 路径没有命中任何插件 manifest.apiRoutes 时返回 handled=false，调用方继续走静态资源/SPA 或 404；
// 命中后在这里统一做方法放行、限流、安全头、请求/响应头校验、请求体上限、超时/异常映射与转发。

type pluginAPIHTTPService interface {
	MatchAPIRoute(path string) (service.PluginAPIRouteMatch, bool)
	ServeAPI(ctx context.Context, pluginID string, req plugin.APIHTTPRequest) (plugin.APIHTTPResponse, error)
}

const (
	pluginAPICSP = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"

	pluginAPIMaxRequestHeaders     = 48
	pluginAPIMaxRequestHeaderBytes = 16 << 10 // 16KiB
	pluginAPIMaxRequestHeaderValue = 4 << 10  // 4KiB
	pluginAPIMaxRequestBody        = 2 << 20  // 2MiB
	pluginAPIMaxResponseHeaderLen  = 2 << 10  // 2KiB
)

// 逐跳头与宿主内部头不转发给插件；Host / Content-Length 也不转发（插件无需信任它们）。
var pluginAPIExcludedRequestHeaders = map[string]bool{
	"Host":                true,
	"Content-Length":      true,
	"Connection":          true,
	"Keep-Alive":          true,
	"Proxy-Authenticate":  true,
	"Proxy-Authorization": true,
	"Te":                  true,
	"Trailer":             true,
	"Transfer-Encoding":   true,
	"Upgrade":             true,
}

// 插件响应头白名单（其余一律丢弃；安全头由宿主强制覆盖，插件不可覆盖）。
var pluginAPIResponseHeaderWhitelist = []string{
	"Content-Type",
	"Content-Language",
	"WWW-Authenticate",
	"X-Reader-Google-Bad-Token",
	"Location",
	"Retry-After",
}

// MatchesAPIRoute 报告路径是否命中任一插件声明的 API 前缀。
// 供认证中间件在全局 /api 组之前放行插件 API 请求（真正的启用 / 授权校验在 ServeAPIHTTP 内完成）。
func (h *PluginHandler) MatchesAPIRoute(path string) bool {
	svc, ok := h.service.(pluginAPIHTTPService)
	if !ok {
		return false
	}
	_, found := svc.MatchAPIRoute(path)
	return found
}

// ServeAPIHTTP 尝试处理一个需鉴权 API 请求。handled=false 表示没有命中任何插件 API 前缀。
func (h *PluginHandler) ServeAPIHTTP(c echo.Context) (bool, error) {
	svc, ok := h.service.(pluginAPIHTTPService)
	if !ok {
		return false, nil
	}
	requestPath := c.Request().URL.Path
	match, found := svc.MatchAPIRoute(requestPath)
	if !found {
		return false, nil
	}

	hdr := c.Response().Header()
	hdr.Set("Content-Security-Policy", pluginAPICSP)
	hdr.Set("X-Content-Type-Options", "nosniff")
	hdr.Set("Referrer-Policy", "no-referrer")
	hdr.Set("X-Robots-Tag", "noindex, nofollow")
	hdr.Set("Cache-Control", "no-store")

	method := c.Request().Method
	switch method {
	case http.MethodGet, http.MethodHead, http.MethodPost, http.MethodPut, http.MethodPatch, http.MethodDelete, http.MethodOptions:
	default:
		return true, c.String(http.StatusNotFound, "Not Found")
	}

	limiter := h.apiRateLimiter()
	okAllow, retryAfter := limiter.allow(match.PluginID, c.Request().RemoteAddr)
	if !okAllow {
		seconds := int(retryAfter.Round(time.Second).Seconds())
		if seconds < 1 {
			seconds = 1
		}
		hdr.Set("Retry-After", strconv.Itoa(seconds))
		return true, c.String(http.StatusTooManyRequests, "Too Many Requests")
	}

	relPath := strings.TrimPrefix(requestPath, match.Prefix)
	if relPath == "" {
		relPath = "/"
	}
	if !validAPIRelPath(relPath) {
		return true, c.String(http.StatusBadRequest, "Bad Request")
	}

	headers, tooLarge := collectAPIRequestHeaders(c.Request().Header)
	if tooLarge {
		return true, c.String(http.StatusRequestHeaderFieldsTooLarge, "Request Header Fields Too Large")
	}

	body, tooLargeBody, err := readAPIRequestBody(c.Request())
	if err != nil {
		return true, c.String(http.StatusBadRequest, "Bad Request")
	}
	if tooLargeBody {
		return true, c.String(http.StatusRequestEntityTooLarge, "Request Entity Too Large")
	}

	req := plugin.APIHTTPRequest{
		Prefix:  match.Prefix,
		Method:  method,
		Path:    relPath,
		Query:   c.Request().URL.RawQuery,
		Headers: headers,
		Body:    body,
		BaseURL: h.baseURL(c),
	}
	resp, err := svc.ServeAPI(c.Request().Context(), match.PluginID, req)
	if err != nil {
		return true, h.writeAPIError(c, match.PluginID, err)
	}

	contentType := strings.TrimSpace(resp.ContentType)
	if contentType == "" {
		// 若插件把 Content-Type 放在 Headers 里也接受（仅白名单键）。
		for name, value := range resp.Headers {
			if strings.EqualFold(name, "Content-Type") {
				contentType = strings.TrimSpace(value)
				break
			}
		}
	}
	if contentType == "" {
		contentType = "text/plain; charset=utf-8"
	}
	if strings.ContainsAny(contentType, "\r\n") {
		return true, c.String(http.StatusBadGateway, "Bad Gateway")
	}

	// 白名单响应头（Content-Type 单独处理，避免与上面冲突）。
	for _, name := range pluginAPIResponseHeaderWhitelist {
		if name == "Content-Type" {
			continue
		}
		value := headerValueFold(resp.Headers, name)
		if value == "" || len(value) > pluginAPIMaxResponseHeaderLen || strings.ContainsAny(value, "\r\n") {
			continue
		}
		hdr.Set(name, value)
	}

	if method == http.MethodHead {
		hdr.Set("Content-Type", contentType)
		hdr.Set("Content-Length", strconv.Itoa(len(resp.Body)))
		c.Response().WriteHeader(resp.Status)
		return true, nil
	}
	return true, c.Blob(resp.Status, contentType, resp.Body)
}

// validAPIRelPath 相对路径必须以 / 开头，且不含 NUL、反斜杠、控制字符、空段或 . / .. 点段。
// 宿主在转发前就拒绝目录穿越形态，插件无需再防一遍 %2e%2e 之类的变体。
func validAPIRelPath(rel string) bool {
	if !validPublicRelPath(rel) {
		return false
	}
	for _, r := range rel {
		if r < 0x20 || r == 0x7f {
			return false
		}
	}
	return true
}

// collectAPIRequestHeaders 端到端转发请求头（排除逐跳头 / Host / Content-Length），
// 同名多值 Cookie 用 "; " 拼接、其余用 ", " 拼接；数量 / 总大小 / 单值超限时返回 tooLarge。
func collectAPIRequestHeaders(src http.Header) (map[string]string, bool) {
	out := make(map[string]string)
	count := 0
	totalBytes := 0
	for name, values := range src {
		canonical := http.CanonicalHeaderKey(name)
		if pluginAPIExcludedRequestHeaders[canonical] {
			continue
		}
		if len(values) == 0 {
			continue
		}
		joiner := ", "
		if canonical == "Cookie" {
			joiner = "; "
		}
		value := strings.Join(values, joiner)
		count++
		totalBytes += len(canonical) + len(value)
		if count > pluginAPIMaxRequestHeaders || totalBytes > pluginAPIMaxRequestHeaderBytes || len(value) > pluginAPIMaxRequestHeaderValue {
			return nil, true
		}
		out[canonical] = value
	}
	return out, false
}

// readAPIRequestBody 读取请求体，超过 2MiB 返回 tooLarge。
func readAPIRequestBody(r *http.Request) ([]byte, bool, error) {
	if r.Body == nil {
		return nil, false, nil
	}
	if r.ContentLength > pluginAPIMaxRequestBody {
		return nil, true, nil
	}
	data, err := io.ReadAll(io.LimitReader(r.Body, pluginAPIMaxRequestBody+1))
	if err != nil {
		return nil, false, err
	}
	if len(data) > pluginAPIMaxRequestBody {
		return nil, true, nil
	}
	return data, false, nil
}

func headerValueFold(headers map[string]string, name string) string {
	if headers == nil {
		return ""
	}
	for key, value := range headers {
		if strings.EqualFold(key, name) {
			return value
		}
	}
	return ""
}

func (h *PluginHandler) writeAPIError(c echo.Context, pluginID string, err error) error {
	switch {
	case errors.Is(err, service.ErrPluginNotFound), errors.Is(err, service.ErrPluginDisabled):
		// 插件未安装 / 已停用：不泄露内部状态，统一 404。
		return c.String(http.StatusNotFound, "Not Found")
	case errors.Is(err, service.ErrPluginCapabilityNotGranted):
		// 插件已启用但用户未授予 api:http：明确 403。
		return c.String(http.StatusForbidden, "Forbidden")
	case errors.Is(err, service.ErrPluginAPIHTTPUnsupported):
		return c.String(http.StatusNotImplemented, "Not Implemented")
	case errors.Is(err, service.ErrPluginAPIHTTPResponseTooLarge):
		logger.Warn("plugin api response too large", "module", "handler", "action", "api_http", "resource", "plugin", "result", "failed", "plugin_id", pluginID)
		return c.String(http.StatusBadGateway, "Bad Gateway")
	case errors.Is(err, context.DeadlineExceeded):
		logger.Warn("plugin api request timeout", "module", "handler", "action", "api_http", "resource", "plugin", "result", "failed", "plugin_id", pluginID, "error", err)
		return c.String(http.StatusGatewayTimeout, "Gateway Timeout")
	case errors.Is(err, plugin.ErrTransport):
		logger.Warn("plugin api request unreachable", "module", "handler", "action", "api_http", "resource", "plugin", "result", "failed", "plugin_id", pluginID, "error", err)
		return c.String(http.StatusBadGateway, "Bad Gateway")
	default:
		logger.Warn("plugin api request failed", "module", "handler", "action", "api_http", "resource", "plugin", "result", "failed", "plugin_id", pluginID, "error", err)
		return c.String(http.StatusBadGateway, "Bad Gateway")
	}
}
