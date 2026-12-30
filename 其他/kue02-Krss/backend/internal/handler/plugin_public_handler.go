package handler

import (
	"context"
	"errors"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/plugin"
	"github.com/labstack/echo/v4"
	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

// 通用匿名公开只读路由 handler：不包含任何具体插件特判。
// 由静态资源兜底路由最先调用：路径没有命中任何插件 manifest.publicRoutes 时返回 handled=false，
// 调用方继续走静态资源/SPA；命中后在这里统一做限流、安全头、方法限制、超长/异常映射与转发。

type pluginPublicHTTPService interface {
	MatchPublicRoute(path string) (service.PluginPublicRouteMatch, bool)
	ServePublic(ctx context.Context, pluginID string, req plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error)
}

const (
	pluginPublicCSP = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
	// 透传给插件的匿名请求头白名单（不传 Cookie/Authorization/Origin/Referer）。
	pluginPublicHeaderMaxLen = 512
)

var pluginPublicRequestHeaders = []string{
	"Accept", "Accept-Language", "User-Agent", "If-None-Match", "If-Modified-Since",
}

// ServePublicHTTP 尝试处理一个匿名公开请求。handled=false 表示没有命中任何插件公开前缀。
func (h *PluginHandler) ServePublicHTTP(c echo.Context) (bool, error) {
	svc, ok := h.service.(pluginPublicHTTPService)
	if !ok {
		return false, nil
	}
	requestPath := c.Request().URL.Path
	match, found := svc.MatchPublicRoute(requestPath)
	if !found {
		return false, nil
	}

	hdr := c.Response().Header()
	hdr.Set("Content-Security-Policy", pluginPublicCSP)
	hdr.Set("X-Content-Type-Options", "nosniff")
	hdr.Set("Referrer-Policy", "no-referrer")
	hdr.Set("X-Robots-Tag", "noindex, nofollow")
	hdr.Set("Cache-Control", "no-store")

	method := c.Request().Method
	if method != http.MethodGet && method != http.MethodHead {
		hdr.Set("Allow", "GET, HEAD")
		return true, c.String(http.StatusMethodNotAllowed, "Method Not Allowed")
	}

	limiter := h.publicRateLimiter()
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
	if !validPublicRelPath(relPath) {
		return true, c.String(http.StatusBadRequest, "Bad Request")
	}
	headers := make(map[string]string, len(pluginPublicRequestHeaders))
	for _, name := range pluginPublicRequestHeaders {
		if value := strings.TrimSpace(c.Request().Header.Get(name)); value != "" {
			if len(value) > pluginPublicHeaderMaxLen {
				value = value[:pluginPublicHeaderMaxLen]
			}
			headers[name] = value
		}
	}
	req := plugin.PublicHTTPRequest{
		Method:  method,
		Path:    relPath,
		Query:   c.Request().URL.RawQuery,
		Headers: headers,
		BaseURL: h.baseURL(c),
	}
	resp, err := svc.ServePublic(c.Request().Context(), match.PluginID, req)
	if err != nil {
		return true, h.writePublicError(c, match.PluginID, err)
	}

	contentType := strings.TrimSpace(resp.ContentType)
	if contentType == "" {
		contentType = "text/plain; charset=utf-8"
	}
	if strings.ContainsAny(contentType, "\r\n") {
		return true, c.String(http.StatusBadGateway, "Bad Gateway")
	}
	for _, name := range []string{"Content-Language"} {
		if value := resp.Headers[name]; value != "" && !strings.ContainsAny(value, "\r\n") && len(value) <= 128 {
			hdr.Set(name, value)
		}
	}
	if method == http.MethodHead {
		hdr.Set("Content-Type", contentType)
		hdr.Set("Content-Length", strconv.Itoa(len(resp.Body)))
		c.Response().WriteHeader(resp.Status)
		return true, nil
	}
	return true, c.Blob(resp.Status, contentType, resp.Body)
}

// validPublicRelPath 相对路径必须以 / 开头，且不含 NUL、反斜杠、空段或 . / .. 点段。
// 宿主在转发前就拒绝目录穿越形态，插件无需再防一遍 %2e%2e 之类的变体。
func validPublicRelPath(rel string) bool {
	if rel == "" || rel[0] != '/' || strings.ContainsRune(rel, 0) || strings.Contains(rel, "\\") {
		return false
	}
	if strings.Contains(rel, "//") {
		return false
	}
	if rel == "/" {
		return true
	}
	// 单个尾斜杠放宽（/share/<token>/ 与旧实现一致）；双尾斜杠含 "//" 已在上方拒绝。
	rel = strings.TrimSuffix(rel, "/")
	for _, segment := range strings.Split(rel[1:], "/") {
		if segment == "" || segment == "." || segment == ".." {
			return false
		}
	}
	return true
}

func (h *PluginHandler) writePublicError(c echo.Context, pluginID string, err error) error {
	switch {
	case errors.Is(err, service.ErrPluginNotFound), errors.Is(err, service.ErrPluginDisabled):
		// 插件未安装 / 已停用：公开面不泄露内部状态，统一 404。
		return c.String(http.StatusNotFound, "Not Found")
	case errors.Is(err, service.ErrPluginCapabilityNotGranted):
		// 插件已启用但用户未授予 public:http：明确 403（验收负例）。
		return c.String(http.StatusForbidden, "Forbidden")
	case errors.Is(err, service.ErrPluginPublicHTTPUnsupported):
		return c.String(http.StatusNotImplemented, "Not Implemented")
	case errors.Is(err, service.ErrPluginPublicHTTPResponseTooLarge):
		logger.Warn("plugin public response too large", "module", "handler", "action", "public_http", "resource", "plugin", "result", "failed", "plugin_id", pluginID)
		return c.String(http.StatusBadGateway, "Bad Gateway")
	case errors.Is(err, context.DeadlineExceeded), errors.Is(err, plugin.ErrTransport):
		logger.Warn("plugin public request unreachable", "module", "handler", "action", "public_http", "resource", "plugin", "result", "failed", "plugin_id", pluginID, "error", err)
		return c.String(http.StatusBadGateway, "Bad Gateway")
	default:
		logger.Warn("plugin public request failed", "module", "handler", "action", "public_http", "resource", "plugin", "result", "failed", "plugin_id", pluginID, "error", err)
		return c.String(http.StatusBadGateway, "Bad Gateway")
	}
}

// originFromRequest 从请求里取原始 origin（scheme://host，尾不带 /），不做回环换算。
// 只接受 http/https 与合法 Host；含空白/路径/凭证等异常字符时返回空串，不把用户输入带进链接。
func originFromRequest(c echo.Context) string {
	scheme := c.Scheme()
	if forwarded := firstForwardedValue(c.Request().Header.Get("X-Forwarded-Proto")); forwarded != "" {
		switch strings.ToLower(forwarded) {
		case "http", "https":
			scheme = strings.ToLower(forwarded)
		}
	}
	host := strings.TrimSpace(c.Request().Host)
	if forwarded := firstForwardedValue(c.Request().Header.Get("X-Forwarded-Host")); forwarded != "" {
		host = strings.TrimSpace(forwarded)
	}
	if host == "" || strings.ContainsAny(host, " \t\r\n/\\?#@") {
		return ""
	}
	parsed, err := url.Parse(scheme + "://" + host)
	if err != nil || parsed.Host != host || parsed.Hostname() == "" || parsed.User != nil || parsed.Path != "" {
		return ""
	}
	return parsed.Scheme + "://" + parsed.Host
}

func firstForwardedValue(raw string) string {
	if raw == "" {
		return ""
	}
	if i := strings.IndexByte(raw, ','); i >= 0 {
		raw = raw[:i]
	}
	return strings.TrimSpace(raw)
}
