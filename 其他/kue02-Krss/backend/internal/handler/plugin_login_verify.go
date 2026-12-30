package handler

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"

	"github.com/labstack/echo/v4"

	"krss/backend/internal/service"
)

const pluginLoginVerifyMaxBody = 4 << 20

type pluginLoginVerifyResumeRequest struct {
	Token string `json:"token"`
}

// RegisterVerifyPublicRoutes 注册内嵌登录安全验证的公开代理路由（不走 JWT）。
//
// 授权靠会话创建接口签发的 256 位随机 token；iframe 用 sandbox（不含 allow-same-origin）
// 加载代理页，页面内请求同源代理时带 Origin: null，所以响应统一回 Access-Control-Allow-Origin: *。
func (h *PluginHandler) RegisterVerifyPublicRoutes(e *echo.Echo) {
	e.GET("/api/plugin-login-verify/:token", h.LoginVerifyPage)
	e.Any("/api/plugin-login-verify/:token/*", h.LoginVerifyProxy)
}

// CreateLoginVerifySession 为一个插件签发内嵌登录安全验证会话（JWT 路由）。
func (h *PluginHandler) CreateLoginVerifySession(c echo.Context) error {
	svc, ok := h.service.(service.PluginLoginVerifyService)
	if !ok {
		return c.JSON(http.StatusNotImplemented, errorResponse{Error: "login verify not supported"})
	}
	var desc service.PluginLoginVerifyDescriptor
	if err := c.Bind(&desc); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	info, err := svc.CreateLoginVerifySession(c.Request().Context(), strings.TrimSpace(c.Param("id")), desc)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, info)
}

// ResumeLoginVerify 验证完成后用同一登录会话重新拉起二维码（JWT 路由）。
func (h *PluginHandler) ResumeLoginVerify(c echo.Context) error {
	svc, ok := h.service.(service.PluginLoginVerifyService)
	if !ok {
		return c.JSON(http.StatusNotImplemented, errorResponse{Error: "login verify not supported"})
	}
	var req pluginLoginVerifyResumeRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	token := strings.TrimSpace(req.Token)
	if token == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "token is required"})
	}
	result, err := svc.ResumeLoginVerify(c.Request().Context(), strings.TrimSpace(c.Param("id")), token)
	if err != nil {
		return writeInvokeServiceError(c, err, strings.TrimSpace(c.Param("id")), "login.resume")
	}
	return c.JSON(http.StatusOK, result)
}

// LoginVerifyPage 代理验证页首屏（路径取会话描述里的 entryPath）。
func (h *PluginHandler) LoginVerifyPage(c echo.Context) error {
	svc, ok := h.service.(service.PluginLoginVerifyService)
	if !ok {
		return loginVerifyErrorPage(c, http.StatusNotImplemented, "当前版本不支持内嵌安全验证，请升级插件或 Krss。")
	}
	token := strings.TrimSpace(c.Param("token"))
	resp, err := svc.ProxyLoginVerify(c.Request().Context(), token, http.MethodGet, "", c.Request().Header, nil)
	if err != nil {
		return loginVerifyProxyErrorPage(c, err)
	}
	return writeVerifyProxyResponse(c, token, resp)
}

// LoginVerifyProxy 代理验证页里的接口调用与子导航；响应里的 Cookie 由插件会话 jar 吸收，不回写浏览器。
func (h *PluginHandler) LoginVerifyProxy(c echo.Context) error {
	// CORS 预检：不进入插件代理，直接按请求头应答。
	if c.Request().Method == http.MethodOptions {
		setVerifyCORSHeaders(c)
		c.Response().Header().Set("Access-Control-Max-Age", "600")
		return c.NoContent(http.StatusNoContent)
	}
	svc, ok := h.service.(service.PluginLoginVerifyService)
	if !ok {
		return loginVerifyErrorPage(c, http.StatusNotImplemented, "当前版本不支持内嵌安全验证，请升级插件或 Krss。")
	}
	token := strings.TrimSpace(c.Param("token"))
	body, err := io.ReadAll(io.LimitReader(c.Request().Body, pluginLoginVerifyMaxBody+1))
	if err != nil {
		return loginVerifyErrorPage(c, http.StatusBadRequest, "请求读取失败，请重试。")
	}
	if len(body) > pluginLoginVerifyMaxBody {
		return loginVerifyErrorPage(c, http.StatusRequestEntityTooLarge, "请求内容过大。")
	}
	path := "/" + c.Param("*")
	if rawQuery := c.QueryString(); rawQuery != "" {
		path += "?" + rawQuery
	}
	resp, err := svc.ProxyLoginVerify(c.Request().Context(), token, c.Request().Method, path, c.Request().Header, body)
	if err != nil {
		return loginVerifyProxyErrorPage(c, err)
	}
	return writeVerifyProxyResponse(c, token, resp)
}

func loginVerifyProxyErrorPage(c echo.Context, err error) error {
	switch {
	case errors.Is(err, service.ErrPluginLoginVerifySessionExpired):
		return loginVerifyErrorPage(c, http.StatusGone, "验证会话已过期，请关闭验证窗口重新扫码。")
	case errors.Is(err, service.ErrPluginDisabled),
		errors.Is(err, service.ErrPluginCapabilityNotGranted),
		errors.Is(err, service.ErrPluginCredentialPermissionUndeclared):
		return loginVerifyErrorPage(c, http.StatusGone, "插件已停用或凭证授权已撤回，请关闭验证窗口后重新扫码。")
	}
	return loginVerifyErrorPage(c, http.StatusBadGateway, "安全验证页加载失败，请稍后重试或重新扫码。")
}

func writeVerifyProxyResponse(c echo.Context, token string, resp *service.PluginLoginVerifyProxyResponse) error {
	prefix := "/api/plugin-login-verify/" + url.PathEscape(token)
	mainOrigin := resp.Origin
	var extraOrigins []string
	if len(resp.Origins) > 0 {
		mainOrigin = resp.Origins[0]
		extraOrigins = resp.Origins[1:]
	}
	verifyOrigins := newVerifyProxyOrigins(prefix, mainOrigin, extraOrigins)
	publicOrigin := verifyPublicOrigin(c)
	headers := c.Response().Header()
	setVerifyCORSHeaders(c)
	headers.Set("Cache-Control", "no-store")
	headers.Set("X-Content-Type-Options", "nosniff")
	// 验证页 URL 里带会话 token：任何外链请求都不带 Referer，避免泄漏能力地址。
	headers.Set("Referrer-Policy", "no-referrer")
	headers.Set("Content-Security-Policy", "sandbox allow-scripts allow-forms allow-popups; frame-ancestors 'self'")
	if resp.Location != "" {
		rewritten, ok := rewriteVerifyLocationFor(resp.Location, prefix, verifyOrigins, resp.Origin)
		if !ok {
			return loginVerifyErrorPage(c, http.StatusBadGateway, "安全验证页尝试跳转到站外，已阻止。请关闭验证窗口后重新扫码。")
		}
		headers.Set("Location", rewritten)
	}
	contentType := normalizeVerifyContentType(resp.ContentType, resp.Body)
	body := resp.Body
	lowerContentType := strings.ToLower(contentType)
	if strings.Contains(lowerContentType, "text/html") {
		if contentType == "" {
			contentType = "text/html; charset=utf-8"
		}
		body = rewriteVerifyBodyURLsFor(body, prefix, verifyOrigins, resp.Origin)
		body = injectPluginVerifyScript(body, prefix, token, mainOrigin, resp.EntryPath, resp.SuccessTexts, extraOrigins...)
	} else if strings.Contains(lowerContentType, "text/css") {
		// 代理回来的样式表里的 url(/...) / 同源绝对地址也要留在验证会话前缀下。
		body = rewriteVerifyBodyURLsFor(body, prefix, verifyOrigins, resp.Origin)
	} else if strings.Contains(lowerContentType, "application/json") || strings.Contains(lowerContentType, "+json") {
		// 上游 403 等 JSON 里的 redirect / next 也常带同源绝对 URL（知乎风控返回
		// {"error":{"redirect":"https:\/\/www.zhihu.com\/account\/unhuman?..."}}），
		// 前端脚本会直接 location.href = redirect；不改写就会跳出代理会话。
		body = rewriteVerifyJSONBodyFor(body, prefix, verifyOrigins, resp.Origin, publicOrigin)
	}
	return c.Blob(resp.Status, contentType, body)
}

// verifyPublicOrigin 返回浏览器访问宿主用的 scheme://host，用于 JSON 里的代理地址。
// 上游验证页 JS 会用 new URL(str) 校验重写后的脚本/资源地址，相对路径会校验失败，
// 因此 JSON 里的改写结果必须带上宿主绝对 origin。
func verifyPublicOrigin(c echo.Context) string {
	host := strings.TrimSpace(c.Request().Host)
	if host == "" {
		return ""
	}
	scheme := "http"
	if c.Request().TLS != nil || strings.EqualFold(strings.TrimSpace(c.Request().Header.Get("X-Forwarded-Proto")), "https") {
		scheme = "https"
	}
	return scheme + "://" + host
}

// normalizeVerifyContentType 修正上游验证页脚本的 MIME。
// 部分验证码服务（如网易易盾 via 知乎 captcha）返回 text/plain 或不带 Content-Type 的 JS；
// 代理层带 X-Content-Type-Options: nosniff 时，crossorigin=anonymous 的 <script> 会因 MIME
// 校验被浏览器拒绝执行，页面就一直停在「开始验证」。按内容识别 JS 并补上标准 MIME。
func normalizeVerifyContentType(contentType string, body []byte) string {
	media := strings.ToLower(strings.TrimSpace(strings.Split(contentType, ";")[0]))
	switch media {
	case "application/javascript", "text/javascript", "application/ecmascript", "text/ecmascript":
		return "application/javascript; charset=utf-8"
	case "", "text/plain", "application/octet-stream":
	default:
		return contentType
	}
	trimmed := bytes.TrimSpace(bytes.TrimPrefix(body, []byte{0xEF, 0xBB, 0xBF}))
	if len(trimmed) == 0 || trimmed[0] == '<' || trimmed[0] == '{' || trimmed[0] == '[' {
		return contentType
	}
	head := string(trimmed)
	if len(head) > 64 {
		head = head[:64]
	}
	lower := strings.ToLower(head)
	jsPrefixes := []string{
		"!", "(", ";", "var ", "let ", "const ", "function ", "function(", "window.", "self.",
		`"use strict"`, `'use strict'`, "/*", "//", "import ", "export ",
	}
	for _, prefix := range jsPrefixes {
		if strings.HasPrefix(lower, prefix) {
			return "application/javascript; charset=utf-8"
		}
	}
	if strings.Contains(head, "=>") {
		return "application/javascript; charset=utf-8"
	}
	return contentType
}

func setVerifyCORSHeaders(c echo.Context) {
	headers := c.Response().Header()
	// sandbox iframe 是不透明源，页面内带凭证的 fetch/XHR 会发 Origin: null 并走 CORS 预检；
	// 规范不允许 credentialed 请求配 Access-Control-Allow-Origin: *，必须显式回 null。
	// 其他来源仍按 * 处理且不带 credentials，避免成为任意外站的带 Cookie 代理。
	if strings.TrimSpace(c.Request().Header.Get("Origin")) == "null" {
		headers.Set("Access-Control-Allow-Origin", "null")
		headers.Set("Access-Control-Allow-Credentials", "true")
		headers.Add("Vary", "Origin")
	} else {
		headers.Set("Access-Control-Allow-Origin", "*")
	}
	headers.Set("Access-Control-Allow-Methods", "GET, POST, PUT, PATCH, DELETE, HEAD, OPTIONS")
	allowHeaders := c.Request().Header.Get("Access-Control-Request-Headers")
	if strings.TrimSpace(allowHeaders) == "" {
		allowHeaders = "Content-Type, Accept, Accept-Language, X-Requested-With"
	}
	headers.Set("Access-Control-Allow-Headers", allowHeaders)
}

func loginVerifyErrorPage(c echo.Context, status int, message string) error {
	setVerifyCORSHeaders(c)
	html := `<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><style>body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#fff;color:#52525b;font:13px/1.7 system-ui,-apple-system,sans-serif;padding:24px;text-align:center}</style><body><div>` + message + `</div></body></html>`
	c.Response().Header().Set("Cache-Control", "no-store")
	c.Response().Header().Set("Referrer-Policy", "no-referrer")
	c.Response().Header().Set("X-Content-Type-Options", "nosniff")
	c.Response().Header().Set("Content-Security-Policy", "sandbox allow-scripts allow-forms allow-popups; frame-ancestors 'self'")
	return c.HTML(status, html)
}

// verifyProxyOrigins 是验证会话可代理的源列表及其代理子前缀。
// 下标 0 是主 Origin，映射到 /api/plugin-login-verify/<token>；其余源映射到 .../_o/<i>。
type verifyProxyOrigins struct {
	origins []string
	bases   []string
}

func newVerifyProxyOrigins(prefix, mainOrigin string, extraOrigins []string) verifyProxyOrigins {
	origins := make([]string, 0, 1+len(extraOrigins))
	origins = append(origins, mainOrigin)
	origins = append(origins, extraOrigins...)
	bases := make([]string, len(origins))
	for i := range origins {
		if i == 0 {
			bases[i] = prefix
		} else {
			bases[i] = prefix + "/_o/" + strconv.Itoa(i)
		}
	}
	return verifyProxyOrigins{origins: origins, bases: bases}
}

// baseForURL 按 host（优先 scheme 相同）找允许源的代理前缀。
func (m verifyProxyOrigins) baseForURL(scheme, host string) (string, bool) {
	if host == "" {
		return "", false
	}
	for i, origin := range m.origins {
		u, err := url.Parse(origin)
		if err != nil || !strings.EqualFold(u.Host, host) {
			continue
		}
		if scheme != "" && !strings.EqualFold(u.Scheme, scheme) {
			continue
		}
		return m.bases[i], true
	}
	for i, origin := range m.origins {
		u, err := url.Parse(origin)
		if err == nil && strings.EqualFold(u.Host, host) {
			return m.bases[i], true
		}
	}
	return "", false
}

func (m verifyProxyOrigins) baseForTarget(targetOrigin string) string {
	u, err := url.Parse(strings.TrimSpace(targetOrigin))
	if err == nil && u.Host != "" {
		if base, ok := m.baseForURL(u.Scheme, u.Host); ok {
			return base
		}
	}
	return ""
}

func (m verifyProxyOrigins) isProxyPath(path string) bool {
	for _, base := range m.bases {
		if path == base || strings.HasPrefix(path, base+"/") {
			return true
		}
	}
	return false
}

// rewriteVerifyLocation 把上游重定向改写到当前验证会话的代理前缀下。
// 站外地址返回 ok=false（调用方阻止跳转，防止把带 token 的验证会话带出去）。
func rewriteVerifyLocation(location, origin, prefix string, extraOrigins ...string) (string, bool) {
	om := newVerifyProxyOrigins(prefix, origin, extraOrigins)
	return rewriteVerifyLocationFor(location, prefix, om, origin)
}

func rewriteVerifyLocationFor(location, prefix string, om verifyProxyOrigins, targetOrigin string) (string, bool) {
	location = strings.TrimSpace(location)
	if location == "" {
		return "", true
	}
	if strings.HasPrefix(location, "/") && !strings.HasPrefix(location, "//") {
		base := om.baseForTarget(targetOrigin)
		if base == "" {
			return "", false
		}
		return base + location, true
	}
	target, err := url.Parse(location)
	if err != nil || target.Host == "" || target.User != nil {
		return "", false
	}
	if target.Scheme != "" && target.Scheme != "http" && target.Scheme != "https" {
		return "", false
	}
	if target.Scheme == "" && !strings.HasPrefix(location, "//") {
		return "", false
	}
	base, ok := om.baseForURL(target.Scheme, target.Host)
	if !ok {
		return "", false
	}
	path := target.EscapedPath()
	if path == "" {
		path = "/"
	}
	rest := path
	if target.RawQuery != "" {
		rest += "?" + target.RawQuery
	}
	if target.Fragment != "" {
		rest += "#" + target.EscapedFragment()
	}
	return base + rest, true
}

// rewriteVerifyBodyURLs 把上游 HTML/CSS 里指向主源或允许子源的根相对/绝对 URL 改写到代理前缀下。
func rewriteVerifyBodyURLs(body []byte, prefix, origin string, extraOrigins ...string) []byte {
	om := newVerifyProxyOrigins(prefix, origin, extraOrigins)
	return rewriteVerifyBodyURLsFor(body, prefix, om, origin)
}

func rewriteVerifyBodyURLsFor(body []byte, prefix string, om verifyProxyOrigins, targetOrigin string) []byte {
	if len(om.origins) == 0 {
		return body
	}
	basePrefix := om.baseForTarget(targetOrigin)
	if basePrefix == "" {
		basePrefix = prefix
	}
	s := string(body)
	// 根相对路径（/foo）在代理前缀页里默认会打到宿主根，必须改写到当前验证源的代理前缀下。
	quotedAttr := regexp.MustCompile(`(?i)(\s(?:src|href|action|poster|data-src|data-href|data-url)\s*=\s*["'])/([^/])`)
	s = quotedAttr.ReplaceAllString(s, `${1}`+basePrefix+`/${2}`)
	unquotedAttr := regexp.MustCompile(`(?i)(\s(?:src|href|action|poster|data-src|data-href|data-url)\s*=\s*)/([^/])`)
	s = unquotedAttr.ReplaceAllString(s, `${1}`+basePrefix+`/${2}`)
	s = rewriteSrcsetAttrs(s, basePrefix)
	cssURL := regexp.MustCompile(`(?i)url\(\s*(['"]?)/([^/])`)
	s = cssURL.ReplaceAllString(s, `url(${1}`+basePrefix+`/${2}`)
	metaRefresh := regexp.MustCompile(`(?i)(content\s*=\s*["'][^"']*url=)/([^/])`)
	s = metaRefresh.ReplaceAllString(s, `${1}`+basePrefix+`/${2}`)

	// 替换每个允许源的绝对地址（https://host/、http://host/、//host/）与裸 origin。
	for i, origin := range om.origins {
		u, err := url.Parse(origin)
		if err != nil || u.Host == "" {
			continue
		}
		base := om.bases[i]
		for _, scheme := range []string{"https://", "http://"} {
			s = strings.ReplaceAll(s, scheme+u.Host+"/", base+"/")
		}
		s = strings.ReplaceAll(s, "//"+u.Host+"/", base+"/")
		originBoundary := regexp.MustCompile(`(?i)(?:https?:)?//` + regexp.QuoteMeta(u.Host) + `($|[?#"'\s)>])`)
		s = originBoundary.ReplaceAllString(s, base+`/${1}`)
	}
	return []byte(s)
}

// rewriteVerifyJSONBody 递归改写 JSON 响应里的字符串 URL，使其留在验证会话前缀下。
func rewriteVerifyJSONBody(body []byte, prefix, origin string, extraOrigins ...string) []byte {
	om := newVerifyProxyOrigins(prefix, origin, extraOrigins)
	return rewriteVerifyJSONBodyFor(body, prefix, om, origin, "")
}

func rewriteVerifyJSONBodyFor(body []byte, prefix string, om verifyProxyOrigins, targetOrigin, publicOrigin string) []byte {
	trimmed := bytes.TrimSpace(body)
	if len(trimmed) == 0 {
		return body
	}
	var v any
	if err := json.Unmarshal(trimmed, &v); err != nil {
		return body
	}
	out, err := json.Marshal(rewriteVerifyJSONValue(v, prefix, om, targetOrigin, publicOrigin))
	if err != nil {
		return body
	}
	return out
}

func rewriteVerifyJSONValue(v any, prefix string, om verifyProxyOrigins, targetOrigin, publicOrigin string) any {
	switch t := v.(type) {
	case string:
		return rewriteVerifyJSONStringFor(t, prefix, om, targetOrigin, publicOrigin)
	case []any:
		for i := range t {
			t[i] = rewriteVerifyJSONValue(t[i], prefix, om, targetOrigin, publicOrigin)
		}
		return t
	case map[string]any:
		for k, val := range t {
			t[k] = rewriteVerifyJSONValue(val, prefix, om, targetOrigin, publicOrigin)
		}
		return t
	default:
		return v
	}
}

func rewriteVerifyJSONString(raw, prefix, origin string, extraOrigins ...string) string {
	om := newVerifyProxyOrigins(prefix, origin, extraOrigins)
	return rewriteVerifyJSONStringFor(raw, prefix, om, origin, "")
}

func rewriteVerifyJSONStringFor(raw, prefix string, om verifyProxyOrigins, targetOrigin, publicOrigin string) string {
	absProxy := func(path string) string {
		if publicOrigin == "" {
			return path
		}
		return strings.TrimRight(publicOrigin, "/") + path
	}
	s := strings.TrimSpace(raw)
	if s == "" {
		return raw
	}
	for i, origin := range om.origins {
		base := om.bases[i]
		parsed, err := url.Parse(origin)
		if err != nil || parsed.Host == "" {
			continue
		}
		altScheme := "http"
		if parsed.Scheme == "http" {
			altScheme = "https"
		}
		variants := []string{
			parsed.Scheme + "://" + parsed.Host,
			altScheme + "://" + parsed.Host,
			"//" + parsed.Host,
		}
		for _, prefixURL := range variants {
			if s == prefixURL {
				return absProxy(base + "/")
			}
			if strings.HasPrefix(s, prefixURL+"/") {
				return absProxy(base + s[len(prefixURL):])
			}
		}
	}
	if strings.HasPrefix(s, "/") && !strings.HasPrefix(s, "//") {
		if om.isProxyPath(s) {
			return absProxy(s)
		}
		base := om.baseForTarget(targetOrigin)
		if base == "" {
			base = prefix
		}
		return absProxy(base + s)
	}
	return raw
}

// rewriteSrcsetAttrs 改写 srcset 属性里的根相对候选地址（如 "/a.png 1x, /b.png 2x"）。
func rewriteSrcsetAttrs(html, prefix string) string {
	re := regexp.MustCompile(`(?i)(\s(?:srcset|imagesrcset|data-srcset)\s*=\s*)(["'])([^"']*)(["'])`)
	return re.ReplaceAllStringFunc(html, func(match string) string {
		parts := re.FindStringSubmatch(match)
		if len(parts) != 5 {
			return match
		}
		candidates := strings.Split(parts[3], ",")
		for i, candidate := range candidates {
			fields := strings.Fields(strings.TrimSpace(candidate))
			if len(fields) == 0 {
				continue
			}
			if strings.HasPrefix(fields[0], "/") && !strings.HasPrefix(fields[0], "//") {
				fields[0] = prefix + fields[0]
			}
			candidates[i] = strings.Join(fields, " ")
		}
		return parts[1] + parts[2] + strings.Join(candidates, ", ") + parts[4]
	})
}

const verifyInjectScriptTemplate = `(function () {
  var P = "__PREFIX__", T = "__TOKEN__", O = "__ORIGIN__", E = "__ENTRY__", S = __TEXTS__;
  var ORIGS = __ORIGINS__, ORIGB = [];
  for (var oi = 0; oi < ORIGS.length; oi++) ORIGB.push(oi === 0 ? P : P + "/_o/" + oi);
  // 把地址栏路径还原成上游原始路径（去掉代理前缀），让上游 SPA 路由（如 React Router
  // 的 catch-all）读到 /account/unhuman 而不是 /api/plugin-login-verify/<token>/account/unhuman，
  // 否则它会反复 window.location = pathname+search 造成整页重载死循环。页面内请求与
  // 后续跳转仍由 fetch/XHR 包装、服务端 HTML/JSON 改写留在代理会话里。
  try {
    var CP = location.pathname || "";
    if (CP === P) {
      // 入口页的浏览器地址是 /api/plugin-login-verify/<token>，但上游实际命中的是会话入口路径
      // （如 /account/unhuman?...）；还原成入口路径而不是 "/"，否则 SPA 路由匹配不到页面白屏。
      var EN = (typeof E === "string" && E.charAt(0) === "/") ? E : "/";
      history.replaceState(history.state, "", EN + location.hash);
    } else if (CP.indexOf(P + "/") === 0) {
      history.replaceState(history.state, "", CP.slice(P.length) + location.search + location.hash);
    }
  } catch (e) {}
  // 沙箱 iframe（无 allow-same-origin）里访问 localStorage/sessionStorage/document.cookie 会抛
  // SecurityError，像知乎安全验证页这类 SPA 会因此在启动阶段直接白屏。用内存 Storage 与空 cookie
  // 兜底：验证页只读不写本机登录态，真正的上游 Cookie 由宿主插件的 cookie jar 持有。
  function MS() {
    var d = {};
    return {
      getItem: function (k) { k = String(k); return Object.prototype.hasOwnProperty.call(d, k) ? d[k] : null; },
      setItem: function (k, v) { d[String(k)] = String(v); },
      removeItem: function (k) { delete d[String(k)]; },
      clear: function () { d = {}; },
      key: function (i) { var ks = Object.keys(d); return i >= 0 && i < ks.length ? ks[i] : null; },
      get length() { return Object.keys(d).length; }
    };
  }
  try { Object.defineProperty(window, "localStorage", { value: MS(), configurable: true }); } catch (e) {}
  try { Object.defineProperty(window, "sessionStorage", { value: MS(), configurable: true }); } catch (e) {}
  try {
    var DC = Document.prototype;
    var CD = Object.getOwnPropertyDescriptor(DC, "cookie");
    if (CD && CD.get) {
      Object.defineProperty(DC, "cookie", {
        configurable: true,
        get: function () { try { return CD.get.call(this); } catch (e) { return ""; } },
        set: function (v) { try { CD.set.call(this, v); } catch (e) {} }
      });
    }
  } catch (e) {}
  // 沙箱无 allow-same-origin 时文档是 opaque origin，即使是自己创建的 about:blank 子 iframe，
  // 父页读 iframe.contentWindow 的属性也会被 Chrome 以跨源拒绝。网易易盾验证码核心会用隐藏空白
  // iframe 探测安全全局对象（读取 contentWindow.parseInt）并抛 SecurityError，导致弹层永远不显示。
  // 对无 src 且不在弹层结构内的空白辅助 iframe，contentWindow 直接回退为当前 window。
  try {
    var IFD = Object.getOwnPropertyDescriptor(HTMLIFrameElement.prototype, "contentWindow");
    if (IFD && IFD.get) {
      Object.defineProperty(HTMLIFrameElement.prototype, "contentWindow", {
        configurable: true,
        enumerable: IFD.enumerable,
        get: function () {
          var w = IFD.get.call(this);
          try {
            if (w && !this.getAttribute("src") && !this.className && this.parentNode === document.body) return window;
          } catch (e) {}
          return w;
        }
      });
    }
  } catch (e) {}
  function M(u) {
    if (typeof u !== "string" || !u) return u;
    try {
      for (var oi = 0; oi < ORIGS.length; oi++) {
        var o = ORIGS[oi], h = o.replace(/^https?:\/\//, ""), b = ORIGB[oi];
        var o2 = o.indexOf("https:") === 0 ? "http:" + o.slice(6) : o;
        if (u.indexOf(o + "/") === 0) return b + u.slice(o.length);
        if (u.indexOf(o2 + "/") === 0) return b + u.slice(o2.length);
        if (u === o || u === o2) return b + "/";
        if (u.indexOf("//" + h + "/") === 0) return b + u.slice(2 + h.length);
        if (u === "//" + h) return b + "/";
      }
      if (u.charAt(0) === "/" && u.indexOf("//") !== 0) {
        if (u === P || u.indexOf(P + "/") === 0) return u;
        return P + u;
      }
    } catch (e) {}
    return u;
  }
  try {
    var OF = window.fetch;
    if (OF) {
      window.fetch = function (input, init) {
        try {
          if (typeof input === "string") {
            input = M(input);
          } else if (input && input.url) {
            var nu = M(input.url);
            if (nu !== input.url) {
              init = init || {};
              init.method = init.method || input.method;
              if (!init.headers) init.headers = input.headers;
              if (!init.body && input.body) init.body = input.body;
              input = nu;
            }
          }
        } catch (e) {}
        return OF.call(this, input, init);
      };
    }
  } catch (e) {}
  try {
    var OO = XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open = function (method, url) {
      try { arguments[1] = M(arguments[1]); } catch (e) {}
      return OO.apply(this, arguments);
    };
  } catch (e) {}
  try {
    if (navigator.sendBeacon) {
      var OS = navigator.sendBeacon.bind(navigator);
      navigator.sendBeacon = function (u, d) {
        try { return OS(M(u), d); } catch (e) { return OS(u, d); }
      };
    }
  } catch (e) {}
  try {
    if (typeof Location !== "undefined" && Location.prototype) {
      var LR = Location.prototype.replace;
      if (LR) Location.prototype.replace = function (u) { return LR.call(this, M(String(u))); };
      var LA = Location.prototype.assign;
      if (LA) Location.prototype.assign = function (u) { return LA.call(this, M(String(u))); };
      var HD = Object.getOwnPropertyDescriptor(Location.prototype, "href");
      if (HD && HD.set) {
        Object.defineProperty(Location.prototype, "href", {
          get: HD.get,
          set: function (u) { HD.set.call(this, M(String(u))); },
          configurable: true
        });
      }
    }
  } catch (e) {}
  try {
    var WO = window.open;
    if (WO) window.open = function (u) {
      var args = [M(u)];
      for (var i = 1; i < arguments.length; i++) args.push(arguments[i]);
      return WO.apply(window, args);
    };
  } catch (e) {}
  function RS(v) {
    if (typeof v !== "string") return v;
    return v.split(",").map(function (part) {
      var bits = part.trim().split(/\s+/);
      if (bits[0]) bits[0] = M(bits[0]);
      return bits.join(" ");
    }).join(", ");
  }
  function RC(v) {
    if (typeof v !== "string") return v;
    return v.replace(/url\(\s*(['"]?)(\/(?!\/))/gi, function (m, q, s) {
      return "url(" + q + M(s);
    });
  }
  try {
    var SA = Element.prototype.setAttribute;
    if (SA) {
      Element.prototype.setAttribute = function (name, value) {
        try {
          var n = String(name).toLowerCase();
          if (typeof value === "string") {
            if (n === "srcset" || n === "imagesrcset" || n === "data-srcset") value = RS(value);
            else if (n === "src" || n === "href" || n === "action" || n === "poster" || n === "data-src" || n === "data-href" || n === "data-url") value = M(value);
            else if (n === "style") value = RC(value);
          }
        } catch (e) {}
        return SA.call(this, name, value);
      };
    }
  } catch (e) {}
  function PP(C, p) {
    try {
      if (!C || !C.prototype) return;
      var d = Object.getOwnPropertyDescriptor(C.prototype, p);
      if (!d || !d.set || !d.get) return;
      Object.defineProperty(C.prototype, p, {
        configurable: true,
        enumerable: d.enumerable,
        get: d.get,
        set: function (v) { return d.set.call(this, typeof v === "string" ? M(v) : v); }
      });
    } catch (e) {}
  }
  PP(window.HTMLImageElement, "src");
  PP(window.HTMLScriptElement, "src");
  PP(window.HTMLSourceElement, "src");
  PP(window.HTMLLinkElement, "href");
  PP(window.HTMLIFrameElement, "src");
  PP(window.HTMLFormElement, "action");
  PP(window.HTMLAnchorElement, "href");
  try {
    var SA2 = Element.prototype.setAttribute;
    function fixAttr(el, name) {
      try {
        var v = el.getAttribute && el.getAttribute(name);
        if (!v) return;
        var n = String(name).toLowerCase();
        var nv = (n === "srcset" || n === "imagesrcset" || n === "data-srcset") ? RS(v)
          : n === "style" ? RC(v) : M(v);
        if (nv !== v) SA2.call(el, name, nv);
      } catch (e) {}
    }
    function fixTree(root) {
      if (!root || root.nodeType !== 1) return;
      var names = ["src", "href", "action", "poster", "srcset", "data-src", "data-href", "data-url", "style"];
      for (var i = 0; i < names.length; i++) fixAttr(root, names[i]);
      var list = root.querySelectorAll ? root.querySelectorAll("[src],[href],[action],[poster],[srcset],[data-src],[data-href],[data-url],[style]") : [];
      for (var j = 0; j < list.length; j++) {
        for (var k = 0; k < names.length; k++) fixAttr(list[j], names[k]);
      }
    }
    if (window.MutationObserver) {
      new MutationObserver(function (mutations) {
        for (var i = 0; i < mutations.length; i++) {
          var m = mutations[i];
          if (m.type === "attributes" && m.attributeName) fixAttr(m.target, m.attributeName);
          else if (m.addedNodes) {
            for (var j = 0; j < m.addedNodes.length; j++) fixTree(m.addedNodes[j]);
          }
        }
      }).observe(document.documentElement || document, {
        childList: true, subtree: true, attributes: true,
        attributeFilter: ["src", "href", "action", "poster", "srcset", "imagesrcset", "data-src", "data-href", "data-url", "style"]
      });
    }
  } catch (e) {}
  document.addEventListener("click", function (e) {
    try {
      var a = e.target && e.target.closest ? e.target.closest("a[href]") : null;
      if (!a) return;
      var h = a.getAttribute("href");
      if (!h || h.charAt(0) === "#" || h.indexOf("javascript:") === 0) return;
      var m = M(h);
      if (m !== h) { e.preventDefault(); window.location.href = m; }
    } catch (e) {}
  }, true);
  document.addEventListener("submit", function (e) {
    try {
      var f = e.target;
      if (!f || !f.getAttribute) return;
      var a = f.getAttribute("action");
      if (!a) return;
      var m = M(a);
      if (m !== a) f.setAttribute("action", m);
    } catch (e) {}
  }, true);
  var sent = false;
  function check() {
    if (sent) return;
    var t = (document.body && document.body.innerText) || "";
    for (var i = 0; i < S.length; i++) {
      if (S[i] && t.indexOf(S[i]) >= 0) {
        sent = true;
        try { parent.postMessage({ type: "krss-login-verified", token: T }, "*"); } catch (e) {}
        return;
      }
    }
  }
  setInterval(check, 300);
  check();
})();
`

// injectPluginVerifyScript 给代理回来的验证页注入路径改写与验证成功通知脚本。
//
// 站点无关：只依赖会话里的 origin / 代理前缀 / token / 成功文案。脚本把目标站点的 fetch、
// XHR、sendBeacon、history 与 a/form 导航改写到当前会话代理前缀下，检测到成功文案后用
// postMessage 通知宿主弹窗自动续扫二维码。
func injectPluginVerifyScript(body []byte, prefix, token, origin, entryPath string, successTexts []string, extraOrigins ...string) []byte {
	if len(successTexts) == 0 {
		successTexts = []string{"验证成功", "验证通过"}
	}
	origins := append([]string{origin}, extraOrigins...)
	prefixLiteral, _ := json.Marshal(prefix)
	tokenLiteral, _ := json.Marshal(token)
	originLiteral, _ := json.Marshal(origin)
	entryLiteral, _ := json.Marshal(entryPath)
	originsLiteral, _ := json.Marshal(origins)
	textsLiteral, _ := json.Marshal(successTexts)
	scriptBody := strings.NewReplacer(
		`"__PREFIX__"`, string(prefixLiteral),
		`"__TOKEN__"`, string(tokenLiteral),
		`"__ORIGIN__"`, string(originLiteral),
		`"__ENTRY__"`, string(entryLiteral),
		`__ORIGINS__`, string(originsLiteral),
		`__TEXTS__`, string(textsLiteral),
	).Replace(verifyInjectScriptTemplate)
	script := "<script>" + scriptBody + "</script>"
	out := make([]byte, 0, len(body)+len(script)+64)
	inserted := false
	lower := strings.ToLower(string(body))
	if i := strings.Index(lower, "<head"); i >= 0 {
		if j := strings.IndexByte(string(body)[i:], '>'); j >= 0 {
			pos := i + j + 1
			out = append(out, body[:pos]...)
			out = append(out, []byte(script)...)
			out = append(out, body[pos:]...)
			inserted = true
		}
	}
	if !inserted {
		out = append(out, []byte(script)...)
		out = append(out, body...)
	}
	return out
}

// writeInvokeServiceError 把动作调用错误映射成与 InvokePluginAction 一致的状态码。
func writeInvokeServiceError(c echo.Context, err error, pluginID, actionID string) error {
	switch {
	case errors.Is(err, service.ErrPluginActionNotFound):
		return c.JSON(http.StatusNotFound, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginActionNotInvokable), errors.Is(err, service.ErrPluginSurfaceUndeclared):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginCapabilityNotGranted),
		errors.Is(err, service.ErrPluginCredentialPermissionUndeclared),
		errors.Is(err, service.ErrPluginCredentialSiteUndeclared):
		return c.JSON(http.StatusForbidden, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginCredentialStoreUnavailable):
		return c.JSON(http.StatusInternalServerError, errorResponse{Error: "plugin credential store unavailable"})
	case errors.Is(err, service.ErrPluginLoginVerifySessionExpired):
		return c.JSON(http.StatusGone, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginNotFound), errors.Is(err, service.ErrPluginDisabled), errors.Is(err, service.ErrInvalid):
		return writeServiceError(c, err)
	case errors.Is(err, service.ErrPluginUnreachable):
		return c.JSON(http.StatusBadGateway, errorResponse{Error: "插件没有响应（它可能没在运行）"})
	default:
		var actionErr service.PluginActionError
		if errors.As(err, &actionErr) {
			return c.JSON(http.StatusUnprocessableEntity, errorResponse{Error: actionErr.Reason})
		}
		return c.JSON(http.StatusBadGateway, errorResponse{Error: err.Error()})
	}
}
