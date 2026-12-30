package service

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/plugin"
)

const (
	pluginLoginVerifyTTL       = 15 * time.Minute
	pluginLoginVerifyMaxActive = 64
	pluginLoginVerifyMaxBody   = 4 << 20
)

// PluginLoginVerifyDescriptor 插件在扫码轮询进入 risk_control 时给出的内嵌安全验证描述。
//
// 宿主不认识具体站点：验证页入口、同源范围、成功后通知文案、验证代理动作与续扫动作都由插件声明。
// 验证与续扫动作都由插件实现（plugin.Invoker），宿主只提供带 token 的代理壳与账号能力门禁。
type PluginLoginVerifyDescriptor struct {
	// ActionID 插件内负责代理一次验证请求的动作 id（收到宿主转发的 request，返回代理响应 payload）。
	ActionID string `json:"actionId"`
	// ResumeActionID 验证完成后，用同一登录会话重新拉起二维码的动作 id（返回 qr 首屏结果）。
	ResumeActionID string `json:"resumeActionId"`
	// Params 传给动作的业务参数（如二维码会话 key）；每次代理请求都会带上。
	Params map[string]any `json:"params,omitempty"`
	// Origin 验证页同源站点（如 https://www.zhihu.com）；代理只访问该 origin 下的路径。
	Origin string `json:"origin"`
	// AllowedOrigins 除 Origin 外允许验证页调用的同站源（如 https://captcha.zhihu.com）。
	// 页面里的请求若指向这些源，宿主会把请求映射到验证会话的 /_o/<i>/ 子前缀并转发给插件。
	AllowedOrigins []string `json:"allowedOrigins,omitempty"`
	// EntryPath 初始验证页路径（含查询串，如 /account/unhuman?type=S6E3V1）；空 = "/"。
	EntryPath string `json:"entryPath,omitempty"`
	// AllowedPathPrefixes 允许代理的路径前缀；空 = 该 origin 整站（仅按 origin + 前缀双约束）。
	AllowedPathPrefixes []string `json:"allowedPathPrefixes,omitempty"`
	// SuccessTexts 页面出现这些文案时视为验证完成并通知宿主；空 = 默认 ["验证成功","验证通过"]。
	SuccessTexts []string `json:"successTexts,omitempty"`
	// Lang 当前界面语言（透传给插件动作，用于文案）。
	Lang string `json:"lang,omitempty"`
}

// PluginLoginVerifySessionInfo 创建验证会话后的前端凭据。
type PluginLoginVerifySessionInfo struct {
	Token     string    `json:"token"`
	URL       string    `json:"url"`
	ExpiresAt time.Time `json:"expiresAt"`
}

// PluginLoginVerifyProxyResponse 插件 login.verify 动作返回的代理响应。
type PluginLoginVerifyProxyResponse struct {
	Status       int
	ContentType  string
	Location     string
	Body         []byte
	Origin       string
	Origins      []string
	EntryPath    string
	SuccessTexts []string
}

type pluginLoginVerifySession struct {
	token      string
	pluginID   string
	descriptor PluginLoginVerifyDescriptor
	expiresAt  time.Time
}

// pluginLoginVerifyWireResponse 插件 login.verify 动作 payload 的约定形状。
type pluginLoginVerifyWireResponse struct {
	Status       int    `json:"status"`
	ContentType  string `json:"contentType"`
	Location     string `json:"location"`
	Body         string `json:"body"`
	BodyEncoding string `json:"bodyEncoding"`
}

// ErrPluginLoginVerifySessionExpired 验证会话不存在或已过期（handler 回 410 HTML 提示）。
var ErrPluginLoginVerifySessionExpired = errors.New("plugin login verify session expired")

// PluginLoginVerifyService 内嵌登录安全验证的可选能力（handler 用类型断言取）。
type PluginLoginVerifyService interface {
	CreateLoginVerifySession(ctx context.Context, pluginID string, desc PluginLoginVerifyDescriptor) (PluginLoginVerifySessionInfo, error)
	ProxyLoginVerify(ctx context.Context, token, method, pathAndQuery string, headers http.Header, body []byte) (*PluginLoginVerifyProxyResponse, error)
	ResumeLoginVerify(ctx context.Context, pluginID, token string) (plugin.InvokeResult, error)
}

// CreateLoginVerifySession 校验插件身份与 credentials 能力后，签发一个短期、随机的内嵌验证会话。
func (s *pluginService) CreateLoginVerifySession(ctx context.Context, pluginID string, desc PluginLoginVerifyDescriptor) (PluginLoginVerifySessionInfo, error) {
	meta, err := s.pluginMeta(ctx, pluginID)
	if err != nil {
		return PluginLoginVerifySessionInfo{}, err
	}
	if !s.registry.Enabled(pluginID) {
		return PluginLoginVerifySessionInfo{}, ErrPluginDisabled
	}
	if err := s.requireCredentialAccess(ctx, meta); err != nil {
		return PluginLoginVerifySessionInfo{}, err
	}
	normalized, err := normalizeLoginVerifyDescriptor(desc)
	if err != nil {
		return PluginLoginVerifySessionInfo{}, err
	}
	// 验证 / 续扫动作必须是该插件自己声明且可调用的动作，创建会话时先校验，避免无效描述拖到代理阶段才报错。
	for _, actionID := range []string{normalized.ActionID, normalized.ResumeActionID} {
		action, ok := s.registry.LookupAction(meta.ID, actionID)
		if !ok {
			return PluginLoginVerifySessionInfo{}, ErrPluginActionNotFound
		}
		if _, ok := action.(plugin.Invoker); !ok {
			return PluginLoginVerifySessionInfo{}, ErrPluginActionNotInvokable
		}
	}
	raw := make([]byte, 24)
	if _, err := rand.Read(raw); err != nil {
		return PluginLoginVerifySessionInfo{}, err
	}
	token := hex.EncodeToString(raw)
	now := time.Now()
	session := &pluginLoginVerifySession{
		token:      token,
		pluginID:   meta.ID,
		descriptor: normalized,
		expiresAt:  now.Add(pluginLoginVerifyTTL),
	}
	s.verifyMu.Lock()
	if s.verifySessions == nil {
		s.verifySessions = map[string]*pluginLoginVerifySession{}
	}
	// 清理过期；仍超上限时淘汰最早过期的（本机单用户，正常只会有个位数会话）。
	for key, item := range s.verifySessions {
		if now.After(item.expiresAt) {
			delete(s.verifySessions, key)
		}
	}
	if len(s.verifySessions) >= pluginLoginVerifyMaxActive {
		var oldestKey string
		var oldestExpiry time.Time
		for key, item := range s.verifySessions {
			if oldestKey == "" || item.expiresAt.Before(oldestExpiry) {
				oldestKey = key
				oldestExpiry = item.expiresAt
			}
		}
		if oldestKey != "" {
			delete(s.verifySessions, oldestKey)
		}
	}
	s.verifySessions[token] = session
	s.verifyMu.Unlock()
	return PluginLoginVerifySessionInfo{
		Token:     token,
		URL:       "/api/plugin-login-verify/" + token,
		ExpiresAt: session.expiresAt,
	}, nil
}

func normalizeLoginVerifyDescriptor(desc PluginLoginVerifyDescriptor) (PluginLoginVerifyDescriptor, error) {
	desc.ActionID = strings.TrimSpace(desc.ActionID)
	desc.ResumeActionID = strings.TrimSpace(desc.ResumeActionID)
	if desc.ActionID == "" || desc.ResumeActionID == "" {
		return PluginLoginVerifyDescriptor{}, fmt.Errorf("%w: login verify action is required", ErrInvalid)
	}
	origin := strings.TrimSpace(desc.Origin)
	parsed, err := url.Parse(origin)
	if err != nil || (parsed.Scheme != "http" && parsed.Scheme != "https") || parsed.Host == "" {
		return PluginLoginVerifyDescriptor{}, fmt.Errorf("%w: login verify origin is invalid", ErrInvalid)
	}
	if parsed.Path != "" && parsed.Path != "/" || parsed.RawQuery != "" || parsed.Fragment != "" || parsed.User != nil {
		return PluginLoginVerifyDescriptor{}, fmt.Errorf("%w: login verify origin is invalid", ErrInvalid)
	}
	desc.Origin = parsed.Scheme + "://" + parsed.Host
	allowedOrigins := make([]string, 0, len(desc.AllowedOrigins))
	seenOrigins := map[string]bool{strings.ToLower(desc.Origin): true}
	for _, raw := range desc.AllowedOrigins {
		raw = strings.TrimSpace(raw)
		if raw == "" {
			continue
		}
		parsedAllowed, err := url.Parse(raw)
		if err != nil || (parsedAllowed.Scheme != "http" && parsedAllowed.Scheme != "https") || parsedAllowed.Host == "" {
			return PluginLoginVerifyDescriptor{}, fmt.Errorf("%w: login verify allowed origin is invalid", ErrInvalid)
		}
		if parsedAllowed.Path != "" && parsedAllowed.Path != "/" || parsedAllowed.RawQuery != "" || parsedAllowed.Fragment != "" || parsedAllowed.User != nil {
			return PluginLoginVerifyDescriptor{}, fmt.Errorf("%w: login verify allowed origin is invalid", ErrInvalid)
		}
		canonical := parsedAllowed.Scheme + "://" + parsedAllowed.Host
		if seenOrigins[strings.ToLower(canonical)] {
			continue
		}
		seenOrigins[strings.ToLower(canonical)] = true
		allowedOrigins = append(allowedOrigins, canonical)
	}
	desc.AllowedOrigins = allowedOrigins
	entry := strings.TrimSpace(desc.EntryPath)
	if entry == "" {
		entry = "/"
	}
	if !validVerifyPathAndQuery(entry) {
		return PluginLoginVerifyDescriptor{}, fmt.Errorf("%w: login verify entry path is invalid", ErrInvalid)
	}
	desc.EntryPath = entry
	prefixes := make([]string, 0, len(desc.AllowedPathPrefixes))
	for _, prefix := range desc.AllowedPathPrefixes {
		prefix = strings.TrimSpace(prefix)
		if prefix == "" {
			continue
		}
		if !strings.HasPrefix(prefix, "/") || strings.HasPrefix(prefix, "//") || strings.Contains(prefix, "..") || strings.Contains(prefix, "\\") {
			return PluginLoginVerifyDescriptor{}, fmt.Errorf("%w: login verify path prefix is invalid", ErrInvalid)
		}
		prefixes = append(prefixes, prefix)
	}
	desc.AllowedPathPrefixes = prefixes
	texts := make([]string, 0, len(desc.SuccessTexts))
	for _, text := range desc.SuccessTexts {
		if text = strings.TrimSpace(text); text != "" {
			texts = append(texts, text)
		}
	}
	if len(texts) == 0 {
		texts = []string{"验证成功", "验证通过"}
	}
	desc.SuccessTexts = texts
	desc.Lang = strings.TrimSpace(desc.Lang)
	return desc, nil
}

func validVerifyPathAndQuery(raw string) bool {
	pathPart := raw
	if i := strings.IndexByte(raw, '?'); i >= 0 {
		pathPart = raw[:i]
	}
	if pathPart == "" || !strings.HasPrefix(pathPart, "/") || strings.HasPrefix(pathPart, "//") {
		return false
	}
	if strings.Contains(pathPart, "\\") || strings.Contains(pathPart, "..") {
		return false
	}
	// 拒绝路径里编码后的点/斜杠（%2e / %2f / %5c），防止上游/gateway 之后二次解码绕开前缀白名单。
	// 查询串允许合法的 %2f（上游常把回调 URL 编进 query），只做控制字符检查。
	lower := strings.ToLower(pathPart)
	if strings.Contains(lower, "%2e") || strings.Contains(lower, "%2f") || strings.Contains(lower, "%5c") {
		return false
	}
	for _, r := range raw {
		if r < 0x20 || r == 0x7f {
			return false
		}
	}
	return true
}

func (s *pluginService) lookupLoginVerifySession(token string) (*pluginLoginVerifySession, bool) {
	token = strings.TrimSpace(token)
	if token == "" {
		return nil, false
	}
	now := time.Now()
	s.verifyMu.Lock()
	defer s.verifyMu.Unlock()
	session, ok := s.verifySessions[token]
	if !ok {
		return nil, false
	}
	if now.After(session.expiresAt) {
		delete(s.verifySessions, token)
		return nil, false
	}
	copied := *session
	return &copied, true
}

// ProxyLoginVerify 用会话绑定插件动作代理一次验证页请求（GET 页面、接口 XHR、静态资源）。
// 只访问插件声明的 origin + 路径前缀；浏览器 Cookie/Authorization 不转发，登录态由插件自己的
// 二维码会话 cookie jar 持久化。
func (s *pluginService) ProxyLoginVerify(ctx context.Context, token, method, pathAndQuery string, headers http.Header, body []byte) (*PluginLoginVerifyProxyResponse, error) {
	session, ok := s.lookupLoginVerifySession(token)
	if !ok {
		return nil, ErrPluginLoginVerifySessionExpired
	}
	// 每次代理请求都重新确认插件仍启用且 credentials 能力仍获授（会话有效期内撤权/停用立即失效）。
	meta, err := s.pluginMeta(ctx, session.pluginID)
	if err != nil {
		return nil, err
	}
	if !s.registry.Enabled(session.pluginID) {
		return nil, ErrPluginDisabled
	}
	if err := s.requireCredentialAccess(ctx, meta); err != nil {
		return nil, err
	}
	desc := session.descriptor
	if strings.TrimSpace(pathAndQuery) == "" {
		pathAndQuery = desc.EntryPath
	}
	if i := strings.IndexByte(pathAndQuery, '#'); i >= 0 {
		pathAndQuery = pathAndQuery[:i]
	}
	if !validVerifyPathAndQuery(pathAndQuery) {
		return nil, fmt.Errorf("%w: login verify path is invalid", ErrInvalid)
	}
	allOrigins := append([]string{desc.Origin}, desc.AllowedOrigins...)
	upstreamOrigin := desc.Origin
	upstreamPathAndQuery := pathAndQuery
	if rest, idx, ok := parseVerifyOriginProxyPath(pathAndQuery); ok {
		if idx < 1 || idx >= len(allOrigins) {
			return nil, fmt.Errorf("%w: login verify origin is not allowed", ErrInvalid)
		}
		upstreamOrigin = allOrigins[idx]
		upstreamPathAndQuery = rest
	}
	path := upstreamPathAndQuery
	if i := strings.IndexByte(path, '?'); i >= 0 {
		path = path[:i]
	}
	if len(desc.AllowedPathPrefixes) > 0 && !verifyPathPrefixAllowed(path, desc.AllowedPathPrefixes) {
		return nil, fmt.Errorf("%w: login verify path is not allowed", ErrInvalid)
	}
	method = strings.ToUpper(strings.TrimSpace(method))
	if method == "" {
		method = http.MethodGet
	}
	if len(body) > pluginLoginVerifyMaxBody {
		return nil, fmt.Errorf("%w: login verify body too large", ErrInvalid)
	}
	cleanHeaders := map[string]string{}
	for name, values := range headers {
		lower := strings.ToLower(strings.TrimSpace(name))
		if lower == "" || len(values) == 0 {
			continue
		}
		allowed := lower == "content-type" || lower == "accept" || lower == "accept-language" ||
			strings.HasPrefix(lower, "x-") || strings.HasPrefix(lower, "sec-")
		if !allowed || lower == "x-real-ip" || lower == "x-original-url" || lower == "x-rewrite-url" ||
			strings.HasPrefix(lower, "x-forwarded-") {
			continue
		}
		cleanHeaders[lower] = values[0]
	}
	params := make(map[string]any, len(desc.Params)+1)
	for key, value := range desc.Params {
		params[key] = value
	}
	params["request"] = map[string]any{
		"url":        upstreamOrigin + upstreamPathAndQuery,
		"method":     method,
		"headers":    cleanHeaders,
		"bodyBase64": base64.StdEncoding.EncodeToString(body),
	}
	result, err := s.InvokeHostAction(ctx, session.pluginID, desc.ActionID, plugin.InvokeRequest{
		Params: params,
		Lang:   desc.Lang,
	})
	if err != nil {
		return nil, err
	}
	var wire pluginLoginVerifyWireResponse
	if len(result.Payload) == 0 {
		return nil, errors.New("login verify action returned empty payload")
	}
	if err := json.Unmarshal(result.Payload, &wire); err != nil {
		return nil, fmt.Errorf("login verify action returned invalid payload: %w", err)
	}
	if wire.Status < 100 || wire.Status > 599 {
		return nil, errors.New("login verify action returned invalid status")
	}
	respBody := []byte(wire.Body)
	if strings.EqualFold(wire.BodyEncoding, "base64") {
		decoded, err := base64.StdEncoding.DecodeString(wire.Body)
		if err != nil {
			return nil, fmt.Errorf("login verify action returned invalid base64 body: %w", err)
		}
		respBody = decoded
	}
	if len(respBody) > 8<<20 {
		return nil, errors.New("login verify response too large")
	}
	return &PluginLoginVerifyProxyResponse{
		Status:       wire.Status,
		ContentType:  wire.ContentType,
		Location:     wire.Location,
		Body:         respBody,
		Origin:       upstreamOrigin,
		Origins:      allOrigins,
		EntryPath:    desc.EntryPath,
		SuccessTexts: desc.SuccessTexts,
	}, nil
}

// parseVerifyOriginProxyPath 解析验证页子资源代理路径 /_o/<index>/<upstream-path>。
// index 是 Origin + AllowedOrigins 合并列表里的下标（0 是主 Origin，不写前缀；额外源从 1 开始）。
func parseVerifyOriginProxyPath(raw string) (rest string, index int, ok bool) {
	const marker = "/_o/"
	if !strings.HasPrefix(raw, marker) {
		return "", 0, false
	}
	remaining := raw[len(marker):]
	slash := strings.IndexByte(remaining, '/')
	if slash <= 0 {
		return "", 0, false
	}
	index, err := strconv.Atoi(remaining[:slash])
	if err != nil || index < 0 {
		return "", 0, false
	}
	return remaining[slash:], index, true
}

func verifyPathPrefixAllowed(path string, prefixes []string) bool {
	for _, prefix := range prefixes {
		if prefix == "/" {
			return true
		}
		trimmed := strings.TrimSuffix(prefix, "/")
		if path == trimmed || strings.HasPrefix(path, trimmed+"/") {
			return true
		}
	}
	return false
}

// ResumeLoginVerify 验证完成后调用插件的续扫动作（同一登录会话重新拉起二维码）。
//
// 只接受创建会话时签发的 token：动作 id 与参数固定取会话描述里的 ResumeActionID / Params，
// 不接受客户端临时指定 actionId，避免这个绕过界面贡献校验的入口被用来调插件其它动作。
func (s *pluginService) ResumeLoginVerify(ctx context.Context, pluginID, token string) (plugin.InvokeResult, error) {
	meta, err := s.pluginMeta(ctx, pluginID)
	if err != nil {
		return plugin.InvokeResult{}, err
	}
	if !s.registry.Enabled(meta.ID) {
		return plugin.InvokeResult{}, ErrPluginDisabled
	}
	if err := s.requireCredentialAccess(ctx, meta); err != nil {
		return plugin.InvokeResult{}, err
	}
	session, ok := s.lookupLoginVerifySession(token)
	if !ok || session.pluginID != meta.ID {
		return plugin.InvokeResult{}, ErrPluginLoginVerifySessionExpired
	}
	params := make(map[string]any, len(session.descriptor.Params))
	for key, value := range session.descriptor.Params {
		params[key] = value
	}
	result, err := s.InvokeHostAction(ctx, meta.ID, session.descriptor.ResumeActionID, plugin.InvokeRequest{
		Params:  params,
		Surface: plugin.SurfaceSettingsSection,
	})
	if err == nil {
		// 续扫成功即消费会话，避免同一验证 token 被重放。
		s.verifyMu.Lock()
		delete(s.verifySessions, token)
		s.verifyMu.Unlock()
	}
	return result, err
}
