package service

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/skip2/go-qrcode"

	"krss/backend/pkg/network"
)

// 知乎扫码登录的常量。
//
// 知乎网页端登录走「扫码」这条：拉起登录二维码 -> 用户用知乎 App 扫 -> 轮询 scan_info。
// 与 B 站不同的是知乎的接口要靠 Web 会话 cookie（_xsrf / d_c0）配合，且 d_c0 是后续
// x-zse-96 签名（发评论等）必须的，所以一个二维码对应一份独立的 cookie jar，need 全程复用。
const (
	zhihuBaseURL   = "https://www.zhihu.com"
	zhihuDesktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36"

	// zhihuSessionTTL 是一个二维码会话（cookie jar）在内存里的保留时长。
	// 知乎二维码一般是几分钟内有效，给到 5 分钟足够轮询，过期就回收避免内存泄漏。
	zhihuSessionTTL = 5 * time.Minute
)

// ErrZhihuLoginFailed 汇总知乎登录服务层的错误，便于 handler 用 errors.Is 判断后回 502。
var ErrZhihuLoginFailed = errors.New("zhihu login service failed")

// ZhihuLoginService 用知乎网页端扫码登录换取 Cookie。
//
// 每个 CreateQRCode 会建一个带独立 cookie jar 的 http.Client，预取 _xsrf/Web 会话后
// 拉起二维码，并把这个会话按 token 存进内存 map（mutex + TTL），供 PollQRCode 复用
// 同一份会话。这样扫码前后的 cookie 才连贯，成功时才能拿到 z_c0 / d_c0。
type ZhihuLoginService struct {
	client *network.ClientFactory
	base   string

	mu       sync.Mutex
	sessions map[string]*zhihuLoginSession
}

type zhihuLoginSession struct {
	client    *http.Client
	createdAt time.Time
}

func NewZhihuLoginService(client *network.ClientFactory) *ZhihuLoginService {
	return &ZhihuLoginService{
		client:   client,
		base:     zhihuBaseURL,
		sessions: make(map[string]*zhihuLoginSession),
	}
}

// WithBase 只给单测用，可把 base 指到本地 fixture server。
func (s *ZhihuLoginService) WithBase(base string) *ZhihuLoginService {
	s.base = strings.TrimRight(base, "/")
	return s
}

// clientFor 与 B 站登录一致：走 ClientFactory 的全局客户端（继承全局智能代理）。
func (s *ZhihuLoginService) clientFor(ctx context.Context) *http.Client {
	if s.client != nil {
		return s.client.NewHTTPClientGlobal(ctx, 15*time.Second)
	}
	return &http.Client{Timeout: 15 * time.Second}
}

// newSessionClient 建一个带独立 cookie jar 的会话客户端。
func (s *ZhihuLoginService) newSessionClient(ctx context.Context) *http.Client {
	client := s.clientFor(ctx)
	if jar, err := cookiejar.New(nil); err == nil {
		client.Jar = jar
	}
	return client
}

// setZhihuHeaders 是知乎接口需要的桌面端登录头。
func setZhihuHeaders(req *http.Request, xsrf string) {
	req.Header.Set("User-Agent", zhihuDesktopUA)
	req.Header.Set("Origin", "https://www.zhihu.com")
	req.Header.Set("Referer", "https://www.zhihu.com/signin?next=%2F")
	req.Header.Set("x-requested-with", "fetch")
	req.Header.Set("content-type", "application/json;charset=UTF-8")
	req.Header.Set("Accept", "application/json, text/plain, */*")
	req.Header.Set("Accept-Language", "en-US,en;q=0.9")
	// sec-ch-ua 客户端提示：缺了更容易被知乎反爬判成脚本（对齐参考实现的桌面头）。
	req.Header.Set("sec-ch-ua", `"Not:A-Brand";v="99", "Google Chrome";v="145", "Chromium";v="145"`)
	req.Header.Set("sec-ch-ua-mobile", "?0")
	req.Header.Set("sec-ch-ua-platform", `"Windows"`)
	if xsrf != "" {
		req.Header.Set("x-xsrftoken", xsrf)
	}
}

// do 发一个请求并读回响应体（限 1MB，接口都很小，防异常上游）。
// extra 用来临时补充请求头（如 x-xsrftoken / x-zse-93）；cookie 由 client.Jar 自动收发。
func (s *ZhihuLoginService) do(ctx context.Context, client *http.Client, method, endpoint, body string, extra map[string]string) (*http.Response, []byte, error) {
	var reader io.Reader
	if body != "" {
		reader = strings.NewReader(body)
	}
	req, err := http.NewRequestWithContext(ctx, method, endpoint, reader)
	if err != nil {
		return nil, nil, err
	}
	setZhihuHeaders(req, extra["x-xsrftoken"])
	for k, v := range extra {
		if k == "x-xsrftoken" {
			continue
		}
		req.Header.Set(k, v)
	}
	resp, err := client.Do(req)
	if err != nil {
		return nil, nil, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return resp, nil, err
	}
	return resp, data, nil
}

// jarCookie 从会话 jar 里取某个 cookie 的值（按 base+path 匹配域）。
func (s *ZhihuLoginService) jarCookie(client *http.Client, path, name string) string {
	if client.Jar == nil {
		return ""
	}
	u, err := url.Parse(s.base + path)
	if err != nil {
		return ""
	}
	for _, c := range client.Jar.Cookies(u) {
		if c.Name == name {
			return c.Value
		}
	}
	return ""
}

// prefetchZhihuSession 尽力预取 Web 会话 cookie 与 _xsrf。
//
// 三步都是「尽力而为」：任何一步失败都不阻断主流程（知乎偶尔会风控/降级），
// 只是后续可能少 _xsrf / d_c0。Cookie 全部由 client.Jar 自动收下。
func (s *ZhihuLoginService) prefetchZhihuSession(ctx context.Context, client *http.Client) {
	_, _, _ = s.do(ctx, client, http.MethodGet, s.base+"/signin?next=%2F", "", nil)
	_, _, _ = s.do(ctx, client, http.MethodPost, s.base+"/udid", "{}", map[string]string{
		"x-xsrftoken": s.jarCookie(client, "/", "_xsrf"),
	})
	_, _, _ = s.do(ctx, client, http.MethodGet, s.base+"/api/v3/oauth/captcha/v2?type=captcha_sign_in", "", nil)
}

// CreateQRCode 拉起知乎登录二维码并返回 (link, token, imageDataURL)。
//
// link 是要渲染成二维码的字符串，token 是轮询 key（也是 Handler 里 JSON 的 qrcodeKey）。
func (s *ZhihuLoginService) CreateQRCode(ctx context.Context) (url string, key string, imageDataURL string, err error) {
	client := s.newSessionClient(ctx)
	link, token, imageDataURL, err := s.createQRCodeWithClient(ctx, client)
	if err != nil {
		return "", "", "", err
	}
	// 会话入库：token -> 带 jar 的 client，供 PollQRCode 复用同一会话
	s.storeSession(token, client)
	return link, token, imageDataURL, nil
}

// ResumeQRCode 在用户完成知乎安全验证后，复用同一个会话 cookie jar 重新拉起二维码。
//
// 与 CreateQRCode 的区别只在客户端：这里沿用旧会话的 client（验证通过后的 cookie 都在 jar 里），
// 重新走一遍预取 + 拉码，再把新 token 指向同一个 client；旧 token 随即失效。
func (s *ZhihuLoginService) ResumeQRCode(ctx context.Context, key string) (url string, newKey string, imageDataURL string, err error) {
	key = strings.TrimSpace(key)
	if key == "" {
		return "", "", "", fmt.Errorf("%w: empty qrcode key", ErrZhihuLoginFailed)
	}
	session := s.getSession(key)
	if session == nil {
		return "", "", "", fmt.Errorf("%w: qrcode session not found or expired", ErrZhihuLoginFailed)
	}
	link, token, imageDataURL, err := s.createQRCodeWithClient(ctx, session.client)
	if err != nil {
		return "", "", "", err
	}
	s.storeSession(token, session.client)
	s.deleteSession(key)
	return link, token, imageDataURL, nil
}

func (s *ZhihuLoginService) createQRCodeWithClient(ctx context.Context, client *http.Client) (link, token, imageDataURL string, err error) {
	// 1) 预取会话 cookie / _xsrf（尽力而为；复用会话时也能刷新验证后的 cookie）
	s.prefetchZhihuSession(ctx, client)

	// 2) 拉起二维码
	resp, data, err := s.do(ctx, client, http.MethodPost, s.base+"/api/v3/account/api/login/qrcode", "{}", map[string]string{
		"x-xsrftoken": s.jarCookie(client, "/", "_xsrf"),
	})
	if err != nil {
		return "", "", "", fmt.Errorf("%w: %v", ErrZhihuLoginFailed, err)
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return "", "", "", fmt.Errorf("%w: login qrcode http status %d", ErrZhihuLoginFailed, resp.StatusCode)
	}
	link, token = parseZhihuQRCode(data)
	if link == "" || token == "" {
		return "", "", "", fmt.Errorf("%w: missing link/token (body=%s)", ErrZhihuLoginFailed, truncateBody(data, 200))
	}

	png, err := qrcode.Encode(link, qrcode.Medium, 256)
	if err != nil {
		return "", "", "", fmt.Errorf("%w: qr encode: %v", ErrZhihuLoginFailed, err)
	}
	return link, token, "data:image/png;base64," + base64.StdEncoding.EncodeToString(png), nil
}

// PollQRCode 轮询扫码状态，返回 (status, cookie, message, redirect)。
//
// status ∈ not_scanned | scanned | success | expired | risk_control | error。
// 成功时 cookie 是拼好的请求头格式（须含 z_c0，尽量含 d_c0 与 _xsrf）。
// 知乎反爬/风控（HTTP 403，常见 code=40352「网络环境存在异常」）单独回 risk_control，
// 并带回 redirect（安全验证跳转地址），前端据此提示改用「粘贴 Cookie」或配置干净代理，
// 绝不能把它误报成「二维码已过期」。
func (s *ZhihuLoginService) PollQRCode(ctx context.Context, key string) (string, string, string, string, error) {
	key = strings.TrimSpace(key)
	if key == "" {
		return "", "", "", "", fmt.Errorf("%w: empty qrcode key", ErrZhihuLoginFailed)
	}
	session := s.getSession(key)
	if session == nil {
		// 会话不存在或已过期：当作二维码过期处理，前端就会重新拉二维码。
		return "expired", "", "qrcode session not found or expired", "", nil
	}
	client := session.client

	endpoint := s.base + "/api/v3/account/api/login/qrcode/" + url.PathEscape(key) + "/scan_info"
	resp, data, err := s.do(ctx, client, http.MethodGet, endpoint, "", map[string]string{
		"x-zse-93":         "101_3_3.0",
		"x-requested-with": "fetch",
		"Accept":           "*/*",
		"sec-fetch-dest":   "empty",
		"sec-fetch-mode":   "cors",
		"sec-fetch-site":   "same-origin",
	})
	if err != nil {
		return "", "", "", "", fmt.Errorf("%w: %v", ErrZhihuLoginFailed, err)
	}
	if resp.StatusCode == http.StatusForbidden {
		msg, redirectURL := parseZhihuRiskControl(data)
		if msg == "" {
			msg = "知乎要求完成安全验证，请在弹窗内验证后继续扫码。"
		}
		if redirectURL == "" {
			redirectURL = s.base + "/account/unhuman?type=S6E3V1&need_login=true&from=anticrawl"
		}
		return "risk_control", "", msg, redirectURL, nil
	}
	if resp.StatusCode == http.StatusNotFound {
		return "expired", "", "scan_info http status 404", "", nil
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return "error", "", fmt.Sprintf("scan_info http status %d", resp.StatusCode), "", nil
	}

	status, jsonCookie, message := parseZhihuScanInfo(data)
	if status != "success" {
		return status, "", message, "", nil
	}

	// 成功：补齐 d_c0 / _xsrf（后续 x-zse-96 签名必须 d_c0），再把所有 cookie 合成一条头
	finalCookie := s.finalizeZhihuCookie(ctx, client, jsonCookie)
	s.deleteSession(key)
	return "success", finalCookie, "", "", nil
}

// ZhihuVerifyProxyResponse 是内嵌安全验证代理返回给 handler 的响应。
type ZhihuVerifyProxyResponse struct {
	Status      int
	ContentType string
	Location    string
	Body        []byte
}

// ProxyVerify 用指定二维码会话的 cookie jar 代理知乎安全验证页及其接口调用。
//
// 只允许访问 zhihuBaseURL 下的同源路径；浏览器 iframe 经 Krss 同源反代加载，
// 页面里的 fetch/XHR 由注入脚本改写后也走这里，于是验证产生的 cookie 全部落在
// 该二维码会话的 jar 里，验证完成后再用 ResumeQRCode 续扫就能直接通过。
func (s *ZhihuLoginService) ProxyVerify(ctx context.Context, key, method, pathAndQuery string, body []byte, header http.Header) (*ZhihuVerifyProxyResponse, error) {
	key = strings.TrimSpace(key)
	if key == "" {
		return nil, fmt.Errorf("%w: empty qrcode key", ErrZhihuLoginFailed)
	}
	session := s.getSession(key)
	if session == nil {
		return nil, fmt.Errorf("%w: qrcode session not found or expired", ErrZhihuLoginFailed)
	}
	if !zhihuVerifyPathAllowed(pathAndQuery) {
		return nil, fmt.Errorf("%w: path not allowed", ErrZhihuLoginFailed)
	}
	var reader io.Reader
	if len(body) > 0 {
		reader = bytes.NewReader(body)
	}
	req, err := http.NewRequestWithContext(ctx, method, s.base+pathAndQuery, reader)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrZhihuLoginFailed, err)
	}
	setZhihuHeaders(req, s.jarCookie(session.client, "/", "_xsrf"))
	req.Header.Set("Referer", s.base+"/account/unhuman")
	if ct := header.Get("Content-Type"); ct != "" {
		req.Header.Set("Content-Type", ct)
	}
	if accept := header.Get("Accept"); accept != "" {
		req.Header.Set("Accept", accept)
	}
	// 透传浏览器页面生成/携带的知乎请求头（x-zse-96 签名、x-zse-93、xsrf、fetch 元信息等）。
	for name, values := range header {
		lower := strings.ToLower(name)
		if strings.HasPrefix(lower, "x-") || strings.HasPrefix(lower, "sec-") || lower == "accept-language" {
			if lower == "x-forwarded-for" || lower == "x-real-ip" {
				continue
			}
			for _, v := range values {
				req.Header.Set(lower, v)
			}
		}
	}
	resp, err := session.client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrZhihuLoginFailed, err)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrZhihuLoginFailed, err)
	}
	return &ZhihuVerifyProxyResponse{
		Status:      resp.StatusCode,
		ContentType: resp.Header.Get("Content-Type"),
		Location:    resp.Header.Get("Location"),
		Body:        data,
	}, nil
}

// zhihuVerifyPathAllowed 约束代理只能访问知乎站内页面与接口，避免变成任意 URL 代理。
func zhihuVerifyPathAllowed(pathAndQuery string) bool {
	if !strings.HasPrefix(pathAndQuery, "/") || strings.HasPrefix(pathAndQuery, "//") {
		return false
	}
	path := pathAndQuery
	if i := strings.IndexByte(path, '?'); i >= 0 {
		path = path[:i]
	}
	if strings.Contains(path, "..") || strings.Contains(path, "\\") {
		return false
	}
	allowedPrefixes := []string{"/account/", "/api/", "/antispam/", "/zbst/", "/udid"}
	for _, prefix := range allowedPrefixes {
		if path == strings.TrimSuffix(prefix, "/") || strings.HasPrefix(path, prefix) {
			return true
		}
	}
	return path == "/sc-profiler" || path == "/favicon.ico"
}

// InjectZhihuVerifyPage 给代理回来的知乎验证页注入路径改写与验证成功通知脚本。
//
// 页面里的脚本按 zhihu.com 写死了接口地址，直接放进同源 iframe 会打到 Krss 自己的 /api；
// 注入脚本把 www.zhihu.com 与根路径请求统一改写到 /zhihu-verify-proxy/<key>，并监听
// 「验证成功」文案，用 postMessage 通知宿主弹窗续扫。
func InjectZhihuVerifyPage(body []byte, key string) []byte {
	keyLiteral, _ := json.Marshal(strings.TrimPrefix("/zhihu-verify-proxy/"+url.PathEscape(key), "/zhihu-verify-proxy/"))
	prefixLiteral, _ := json.Marshal("/zhihu-verify-proxy/" + url.PathEscape(key))
	script := `<script>(function(){var P=` + string(prefixLiteral) + `;var K=` + string(keyLiteral) + `;function M(u){if(typeof u!=="string")return u;try{if(u.indexOf("https://www.zhihu.com/")===0)return P+u.slice(21);if(u.indexOf("http://www.zhihu.com/")===0)return P+u.slice(20);if(u.indexOf("//www.zhihu.com/")===0)return P+u.slice(18);if(u[0]==="/"&&u.indexOf("//")!==0&&u.indexOf(P+"/")!==0)return P+u;}catch(e){}return u}function keepZk(u){try{if(typeof u!=="string"||u.indexOf("/account/unhuman")!==0)return u;if(/[?&]zk=/.test(u))return u;return u+(u.indexOf("?")>=0?"&":"?")+"zk="+encodeURIComponent(K)}catch(e){return u}}var OF=window.fetch;if(OF){window.fetch=function(input,init){try{if(typeof input==="string"){var ni=M(input);if(ni!==input){input=ni;init=init||{};init.credentials="include"}}else if(input&&input.url){var nu=M(input.url);if(nu!==input.url){init=init||{};init.method=init.method||input.method;if(!init.headers)init.headers=input.headers;if(!init.body&&input.body)init.body=input.body;init.credentials="include";input=nu}}}catch(e){}return OF.call(this,input,init)}}var OO=XMLHttpRequest.prototype.open;XMLHttpRequest.prototype.open=function(method,url){arguments[1]=M(url);return OO.apply(this,arguments)};if(navigator.sendBeacon){var OS=navigator.sendBeacon.bind(navigator);navigator.sendBeacon=function(u,d){return OS(M(u),d)}}var HP=history.pushState;if(HP){history.pushState=function(state,title,url){return HP.call(this,state,title,keepZk(url))}}var HR=history.replaceState;if(HR){history.replaceState=function(state,title,url){return HR.call(this,state,title,keepZk(url))}}var sent=false;function check(){if(sent)return;var t=(document.body&&document.body.innerText)||"";if(t.indexOf("验证成功")>=0){sent=true;try{parent.postMessage({type:"krss-zhihu-verified"},"*")}catch(e){}}}setInterval(check,400)})();</script>`
	out := make([]byte, 0, len(body)+len(script)+256)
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

// parseZhihuRiskControl 从 403 风控响应里抽 message 与安全验证跳转地址。
func parseZhihuRiskControl(body []byte) (message, redirect string) {
	var m map[string]json.RawMessage
	if err := json.Unmarshal(body, &m); err != nil {
		return "", ""
	}
	em, ok := m["error"]
	if !ok {
		return "", ""
	}
	var e map[string]json.RawMessage
	if json.Unmarshal(em, &e) != nil {
		return "", ""
	}
	return rawString(e, "message", "msg"), rawString(e, "redirect", "redirect_url", "redirectUrl")
}

// finalizeZhihuCookie 成功后再补一次首页与 /api/v4/me，拿到 d_c0 / _xsrf 并合并所有 cookie。
func (s *ZhihuLoginService) finalizeZhihuCookie(ctx context.Context, client *http.Client, jsonCookie string) string {
	// 首页会下发 d_c0 / _xsrf，合并进 jar；/api/v4/me 仅作校验，失败不阻断。
	_, _, _ = s.do(ctx, client, http.MethodGet, s.base+"/", "", nil)
	_, _, _ = s.do(ctx, client, http.MethodGet, s.base+"/api/v4/me", "", nil)

	merged := make(map[string]string)
	// JSON 里给的 cookie / cookies / z_c0 先放进来（可能不在 jar 里）
	for k, v := range parseCookieString(jsonCookie) {
		if v != "" {
			merged[k] = v
		}
	}
	// jar 里的覆盖，更权威（含首页补的 d_c0 / _xsrf / z_c0）
	if client.Jar != nil {
		if u, err := url.Parse(s.base + "/"); err == nil {
			for _, c := range client.Jar.Cookies(u) {
				if c.Name != "" && c.Value != "" {
					merged[c.Name] = c.Value
				}
			}
		}
	}
	return joinZhihuCookie(merged)
}

func (s *ZhihuLoginService) storeSession(key string, client *http.Client) {
	s.mu.Lock()
	defer s.mu.Unlock()
	now := time.Now()
	for k, v := range s.sessions {
		if now.Sub(v.createdAt) > zhihuSessionTTL {
			delete(s.sessions, k)
		}
	}
	s.sessions[key] = &zhihuLoginSession{client: client, createdAt: now}
}

func (s *ZhihuLoginService) getSession(key string) *zhihuLoginSession {
	s.mu.Lock()
	defer s.mu.Unlock()
	session, ok := s.sessions[key]
	if !ok {
		return nil
	}
	if time.Since(session.createdAt) > zhihuSessionTTL {
		delete(s.sessions, key)
		return nil
	}
	return session
}

func (s *ZhihuLoginService) deleteSession(key string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.sessions, key)
}

// parseZhihuQRCode 宽容解析拉起二维码的响应：token 兼容 qrcode_token 字段，
// link 兼容 link/url，且允许被包在 data 里。
func parseZhihuQRCode(body []byte) (link, token string) {
	var m map[string]json.RawMessage
	if err := json.Unmarshal(body, &m); err != nil {
		return "", ""
	}
	link = rawString(m, "link", "url", "qrcode")
	token = rawString(m, "token", "qrcode_token")
	if link == "" || token == "" {
		if dataRaw, ok := m["data"]; ok {
			var nested map[string]json.RawMessage
			if json.Unmarshal(dataRaw, &nested) == nil {
				if link == "" {
					link = rawString(nested, "link", "url", "qrcode")
				}
				if token == "" {
					token = rawString(nested, "token", "qrcode_token")
				}
			}
		}
	}
	return link, token
}

// parseZhihuScanInfo 宽容解析 scan_info 响应，判定扫码状态并抽出 JSON 里的 cookie。
//
// 成功判定（任一命中）：logged_in/success 为 true、userId/user_id 非空、access_token 非空、
// login_status ∈ {CONFIRMED,LOGIN_SUCCESS,SUCCESS,OK,LOGGED_IN}、或 cookies 里有非空 z_c0。
// 过期判定：status==2 或 login_status ∈ {EXPIRED,QR_CODE_EXPIRED,LOGIN_EXPIRED}。
// 已扫判定：status==1。其余 not_scanned。
func parseZhihuScanInfo(body []byte) (status string, cookie string, message string) {
	var m map[string]json.RawMessage
	if err := json.Unmarshal(body, &m); err != nil {
		return "not_scanned", "", ""
	}

	// message：顶层 message/msg，失败再取 error.message/msg
	message = rawString(m, "message", "msg")
	if errRaw, ok := m["error"]; ok && len(bytes.TrimSpace(errRaw)) > 0 && !bytes.Equal(bytes.TrimSpace(errRaw), []byte("null")) {
		var em map[string]json.RawMessage
		if json.Unmarshal(errRaw, &em) == nil {
			if msg := rawString(em, "message", "msg"); msg != "" {
				message = msg
			}
		}
	}

	cookies := extractZhihuCookies(m)

	loginStatus := strings.ToUpper(strings.TrimSpace(rawString(m, "login_status", "loginStatus")))
	successStatus := map[string]bool{
		"CONFIRMED": true, "LOGIN_SUCCESS": true, "SUCCESS": true, "OK": true, "LOGGED_IN": true,
	}
	expiredStatus := map[string]bool{
		"EXPIRED": true, "QR_CODE_EXPIRED": true, "LOGIN_EXPIRED": true,
	}

	if rawBool(m, "logged_in", "loggedIn") ||
		rawBool(m, "success", "is_success", "isSuccess") ||
		rawString(m, "userId", "user_id") != "" ||
		rawString(m, "access_token", "accessToken") != "" ||
		successStatus[loginStatus] ||
		cookies["z_c0"] != "" {
		return "success", joinZhihuCookie(cookies), message
	}

	statusNum, hasStatus := rawInt(m, "status", "code")
	if expiredStatus[loginStatus] {
		return "expired", "", message
	}
	if hasStatus && statusNum == 2 {
		return "expired", "", message
	}
	if hasStatus && statusNum == 1 {
		return "scanned", "", message
	}
	return "not_scanned", "", message
}

// extractZhihuCookies 从 scan_info 的 JSON 里抽 cookie：cookie 串、cookies（串/对象/数组）、z_c0/d_c0/_xsrf 直给字段。
func extractZhihuCookies(m map[string]json.RawMessage) map[string]string {
	out := make(map[string]string)
	if raw, ok := m["cookie"]; ok {
		var s string
		if json.Unmarshal(raw, &s) == nil {
			for k, v := range parseCookieString(s) {
				out[k] = v
			}
		}
	}
	if raw, ok := m["cookies"]; ok {
		var s string
		if json.Unmarshal(raw, &s) == nil {
			for k, v := range parseCookieString(s) {
				out[k] = v
			}
		} else {
			var obj map[string]string
			if json.Unmarshal(raw, &obj) == nil {
				for k, v := range obj {
					if v != "" {
						out[k] = v
					}
				}
			} else {
				var arr []struct {
					Name  string `json:"name"`
					Value string `json:"value"`
				}
				if json.Unmarshal(raw, &arr) == nil {
					for _, c := range arr {
						if c.Name != "" && c.Value != "" {
							out[c.Name] = c.Value
						}
					}
				}
			}
		}
	}
	for _, k := range []string{"z_c0", "d_c0", "_xsrf"} {
		if v := rawString(m, k); v != "" {
			out[k] = v
		}
	}
	return out
}

// parseCookieString 把 "k=v; k2=v2" 解析成 map。
func parseCookieString(s string) map[string]string {
	out := make(map[string]string)
	for _, part := range strings.Split(s, ";") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		k, v, ok := strings.Cut(part, "=")
		if !ok {
			continue
		}
		k = strings.TrimSpace(k)
		v = strings.TrimSpace(v)
		if k != "" && v != "" {
			out[k] = v
		}
	}
	return out
}

// joinZhihuCookie 把 cookie map 拼成请求头格式，z_c0/d_c0/_xsrf 优先在前，其余按字母序。
func joinZhihuCookie(m map[string]string) string {
	preferred := []string{"z_c0", "d_c0", "_xsrf"}
	seen := make(map[string]bool, len(m))
	parts := make([]string, 0, len(m))
	for _, k := range preferred {
		if v := m[k]; v != "" {
			parts = append(parts, k+"="+v)
			seen[k] = true
		}
	}
	rest := make([]string, 0, len(m))
	for k, v := range m {
		if v == "" || seen[k] {
			continue
		}
		rest = append(rest, k)
	}
	sort.Strings(rest)
	for _, k := range rest {
		parts = append(parts, k+"="+m[k])
	}
	return strings.Join(parts, "; ")
}

// decodeRaw 用 UseNumber 解码单个字段，保留整数精度（userId 之类可能是大整数）。
func decodeRaw(raw json.RawMessage) interface{} {
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	var v interface{}
	if err := dec.Decode(&v); err != nil {
		return nil
	}
	return v
}

// rawString 依次尝试多个 key，返回第一个非空字符串（数字转字符串）。
func rawString(m map[string]json.RawMessage, keys ...string) string {
	for _, k := range keys {
		raw, ok := m[k]
		if !ok || len(raw) == 0 {
			continue
		}
		switch t := decodeRaw(raw).(type) {
		case string:
			if t != "" {
				return t
			}
		case json.Number:
			return t.String()
		}
	}
	return ""
}

// rawBool 依次尝试多个 key，把 true/"true"/"1"/非零数字都当 true。
func rawBool(m map[string]json.RawMessage, keys ...string) bool {
	for _, k := range keys {
		raw, ok := m[k]
		if !ok || len(raw) == 0 {
			continue
		}
		switch t := decodeRaw(raw).(type) {
		case bool:
			return t
		case string:
			switch strings.ToLower(strings.TrimSpace(t)) {
			case "true", "1", "yes":
				return true
			}
		case json.Number:
			if t.String() != "" && t.String() != "0" {
				return true
			}
		}
	}
	return false
}

// rawInt 依次尝试多个 key，返回第一个可解析为整数的值。
func rawInt(m map[string]json.RawMessage, keys ...string) (int, bool) {
	for _, k := range keys {
		raw, ok := m[k]
		if !ok || len(raw) == 0 {
			continue
		}
		switch t := decodeRaw(raw).(type) {
		case json.Number:
			if i, err := t.Int64(); err == nil {
				return int(i), true
			}
		case float64:
			return int(t), true
		case string:
			var i int
			if _, err := fmt.Sscanf(strings.TrimSpace(t), "%d", &i); err == nil {
				return i, true
			}
		}
	}
	return 0, false
}

// truncateBody 只用于错误信息里截断响应体（避免把整页 HTML 打进日志）。
func truncateBody(body []byte, max int) string {
	s := strings.TrimSpace(string(body))
	if len(s) <= max {
		return s
	}
	return s[:max]
}
