package service

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"

	"krss/backend/internal/plugin"
	"krss/backend/pkg/logger"
	"krss/backend/pkg/network"
)

// 插件网络代抓（视频评论插件的地基，规格 §3）。
//
// 为什么开这个口：评论要按站点抓第三方 API，而插件页面在沙箱里不能联网
// （opaque origin + CSP connect-src 'none'）、也不能持有用户凭证。把「代抓」收敛到宿主
// 一个受白名单约束的端点，既让插件能联网，又不把浏览器登录态和任意 URL 抓取能力暴露给
// 第三方插件页面。安全四件套缺一不可：白名单 + SSRF 私网拦截 + 超时 + 大小上限（+ 权限校验）。

const (
	// pluginNetTimeout 单次抓取整体超时（评论接口偶尔慢，给 15s）。
	pluginNetTimeout = 15 * time.Second
	// pluginNetMaxBytes 响应体读取上限 2 MiB（超出截断，不报错）。
	pluginNetMaxBytes = 2 << 20
	// pluginNetMaxRedirects 最多跟随 3 次重定向，每次重定向目标都重新校验。
	pluginNetMaxRedirects = 3
)

// defaultPluginNetHostWhitelist 首版主机白名单（评论只用这几个站点）。
// 命中规则：host == suffix 或 host 以 "."+suffix 结尾（见 hostAllowed）。
var defaultPluginNetHostWhitelist = []string{
	"bilibili.com",
	"b23.tv",
	"youtube.com",
	"youtube-nocookie.com",
	"googlevideo.com",
	"ytimg.com",
	"googleapis.com",
	// 知乎评论插件：www/api/zhuanlan.zhihu.com 都命中 "zhihu.com" 后缀。
	"zhihu.com",
}

// allowedPluginNetRequestHeaders 请求头白名单：其余一律丢弃。
// 尤其是 Host —— 一律由目标 URL 决定，插件传的 Host 不在名单内，天然被丢弃。
var allowedPluginNetRequestHeaders = map[string]bool{
	"referer":         true,
	"user-agent":      true,
	"content-type":    true,
	"accept":          true,
	"accept-language": true,
	"origin":          true,
	// 允许插件自带 cookie：这是插件自己向第三方申请的匿名标识（例如 B 站的 buvid），
	// 不是宿主登录态。宿主从不往这里注入任何自己的 cookie/token，插件也读不到宿主
	// localStorage，所以不存在「借宿主身份」的通道。
	"cookie": true,
	// 知乎评论接口签名头（x-zse-93 固定值、x-zse-96 由插件本地按 d_c0 计算）。
	"x-zse-93":         true,
	"x-zse-96":         true,
	"x-requested-with": true,
}

// PluginNetRequest 插件发起的一次代抓请求（对应 POST /api/plugins/:id/net 的 body）。
type PluginNetRequest struct {
	URL     string            `json:"url"`
	Method  string            `json:"method"`
	Headers map[string]string `json:"headers"`
	Body    string            `json:"body"`
	// FeedID 发起请求的条目所属订阅（可选）。带上它就会按该订阅生效的代理出网
	// （订阅 → 文件夹父级链 → 全局，含「智能」档），与 RSS 抓取完全同一套解析。
	FeedID int64 `json:"feedId,omitempty"`
}

// PluginNetResponse 代抓结果：只有 status + content-type + 文本 body（不回其它响应头，避免泄漏）。
type PluginNetResponse struct {
	Status  int               `json:"status"`
	Headers map[string]string `json:"headers"`
	Body    string            `json:"body"`
}

// PluginNetService 插件网络代抓服务。
//
// 「是否允许私网 / loopback」做成可注入开关（默认拒绝）：生产恒为 false；
// 单测用 httptest 本地服务器时传 WithPluginNetAllowPrivate(true) 才能打到 127.0.0.1。
type PluginNetService struct {
	registry *plugin.Registry
	// allowPrivate 是否允许抓私网 / loopback —— **仅供单测**，生产恒为 false。
	allowPrivate bool
	hosts        []string
	timeout      time.Duration
	maxBytes     int64
	// proxyURL 出网代理（可选；只在 proxyHosts 命中的目标上使用，其余目标直连）。
	// 用途：本机/内网访问 youtube 需要走本地代理，而 bilibili 等国内站点直连更快更稳。
	proxyURL *url.URL
	// proxyHosts 使用代理的目标主机后缀（默认 youtube 家族）。
	proxyHosts []string
	// clientFactory 统一出网客户端工厂（与 RSS 抓取同一套代理配置，含智能档域记忆）。
	// 装上之后优先用它按订阅解析代理；env / WithPluginNetProxy 仅作无工厂时的兜底（单测/运维）。
	clientFactory *network.ClientFactory
}

// PluginNetOption 可选装配（便于单测注入白名单 / 超时 / 大小 / 允许私网）。
type PluginNetOption func(*PluginNetService)

// WithPluginNetAllowPrivate 允许抓私网 / loopback —— **仅供单测** 用 httptest 本地服务器。
func WithPluginNetAllowPrivate(allow bool) PluginNetOption {
	return func(s *PluginNetService) { s.allowPrivate = allow }
}

// WithPluginNetHosts 覆盖主机白名单（单测把本地测试服务器域名放进来）。
func WithPluginNetHosts(hosts []string) PluginNetOption {
	return func(s *PluginNetService) { s.hosts = hosts }
}

// WithPluginNetTimeout 覆盖整体超时（单测用极短超时验兜底）。
func WithPluginNetTimeout(d time.Duration) PluginNetOption {
	return func(s *PluginNetService) { s.timeout = d }
}

// WithPluginNetProxy 设置出网代理与使用代理的目标主机后缀（单测 / 运维注入）。
// rawProxy 为空表示不使用代理。hosts 为空时用内置的 youtube 家族默认值。
func WithPluginNetProxy(rawProxy string, hosts []string) PluginNetOption {
	return func(s *PluginNetService) {
		raw := strings.TrimSpace(rawProxy)
		if raw == "" {
			s.proxyURL = nil
			return
		}
		if !strings.Contains(raw, "://") {
			raw = "http://" + raw
		}
		u, err := url.Parse(raw)
		if err != nil || u.Host == "" {
			return
		}
		s.proxyURL = u
		if len(hosts) > 0 {
			s.proxyHosts = hosts
		}
	}
}

// defaultPluginNetProxyHosts 默认走代理的目标：youtube 家族（含头像/缩略图/接口域名）。
var defaultPluginNetProxyHosts = []string{
	"youtube.com",
	"youtube-nocookie.com",
	"googlevideo.com",
	"ytimg.com",
	"googleapis.com",
	"ggpht.com",
}

// WithPluginNetClientFactory 装上统一出网客户端工厂：代抓按请求的 FeedID 解析代理，
// 复用「订阅 → 文件夹父级链 → 全局（含智能档）」的既有逻辑；不装则用下面的简易客户端（单测/独立部署）。
func WithPluginNetClientFactory(f *network.ClientFactory) PluginNetOption {
	return func(s *PluginNetService) { s.clientFactory = f }
}

// WithPluginNetMaxBytes 覆盖响应体上限（单测用极小上限验截断）。
func WithPluginNetMaxBytes(n int64) PluginNetOption {
	return func(s *PluginNetService) { s.maxBytes = n }
}

// NewPluginNetService 构造代抓服务；缺省拒绝私网、用内置白名单 / 15s 超时 / 2 MiB 上限。
func NewPluginNetService(registry *plugin.Registry, opts ...PluginNetOption) *PluginNetService {
	s := &PluginNetService{
		registry:   registry,
		hosts:      defaultPluginNetHostWhitelist,
		timeout:    pluginNetTimeout,
		maxBytes:   pluginNetMaxBytes,
		proxyHosts: defaultPluginNetProxyHosts,
	}
	for _, opt := range opts {
		opt(s)
	}
	// 运维可通过环境变量给 youtube 家族挂代理（KRSS_PLUGIN_NET_PROXY=127.0.0.1:10808）。
	// 选项优先级更高：显式选项已经设过代理就不再被环境变量覆盖。
	if s.proxyURL == nil {
		if raw := os.Getenv("KRSS_PLUGIN_NET_PROXY"); strings.TrimSpace(raw) != "" {
			var hosts []string
			for _, h := range strings.Split(os.Getenv("KRSS_PLUGIN_NET_PROXY_HOSTS"), ",") {
				if h = strings.TrimSpace(h); h != "" {
					hosts = append(hosts, h)
				}
			}
			WithPluginNetProxy(raw, hosts)(s)
		}
	}
	return s
}

// proxyForHost 返回该目标主机应使用的代理：未配置代理或主机不在代理名单里返回 nil（直连）。
func (s *PluginNetService) proxyForHost(host string) *url.URL {
	if s.proxyURL == nil || len(s.proxyHosts) == 0 {
		return nil
	}
	if !hostAllowed(host, s.proxyHosts) {
		return nil
	}
	return s.proxyURL
}

// Fetch 代抓一次：插件在不在（404）→ 开没开（409）→ 有没有 network 权限（403）
// → 解析 request（method / scheme / 白名单 / SSRF）→ 发请求（跟随≤3 次重定向，每跳重校验）
// → 只回文本类、截断到上限。
func (s *PluginNetService) Fetch(ctx context.Context, pluginID string, req PluginNetRequest) (PluginNetResponse, error) {
	// 三道门：插件在不在 → 开没开 → 有没有 network 权限。
	meta, ok := s.registry.Meta(pluginID)
	if !ok {
		return PluginNetResponse{}, ErrPluginNotFound
	}
	if !s.registry.Enabled(pluginID) {
		return PluginNetResponse{}, ErrPluginDisabled
	}
	if !plugin.DeclaresPermission(meta, plugin.PermissionNetwork) {
		return PluginNetResponse{}, ErrPluginNoNetworkPermission
	}

	// 插件 manifest 可以显式声明出网模式（direct/proxy/smart），优先级高于域名规则与全局设置。
	// inherit（默认）不改变任何行为，仍按域名规则 → 订阅链 → 全局解析。
	if mode := plugin.NetworkProxyMode(meta.Network); mode != plugin.NetworkProxyInherit {
		ctx = network.WithProxyOverride(ctx, mode)
	}

	method := strings.ToUpper(strings.TrimSpace(req.Method))
	if method == "" {
		method = http.MethodGet
	}
	if method != http.MethodGet && method != http.MethodPost {
		return PluginNetResponse{}, ErrInvalid
	}
	parsed, err := url.Parse(strings.TrimSpace(req.URL))
	if err != nil {
		return PluginNetResponse{}, ErrInvalid
	}
	if err := s.checkTarget(ctx, parsed); err != nil {
		return PluginNetResponse{}, err
	}

	// body 只对 POST 生效（GET 的 body 按 HTTP 语义忽略）。
	var bodyReader io.Reader
	if method == http.MethodPost && req.Body != "" {
		bodyReader = strings.NewReader(req.Body)
	}
	httpReq, err := http.NewRequest(method, parsed.String(), bodyReader)
	if err != nil {
		return PluginNetResponse{}, fmt.Errorf("%w: %v", ErrPluginNetFetchFailed, err)
	}
	// 请求头白名单：只透传允许的那几个；其余（含 Host）丢弃。
	for name, value := range req.Headers {
		lower := strings.ToLower(strings.TrimSpace(name))
		if !allowedPluginNetRequestHeaders[lower] {
			continue
		}
		httpReq.Header.Set(lower, value)
	}

	callCtx, cancel := context.WithTimeout(ctx, s.timeout)
	defer cancel()
	httpReq = httpReq.WithContext(callCtx)

	start := time.Now()
	resp, err := s.clientFor(callCtx, req.FeedID).Do(httpReq)
	if err != nil {
		// 重定向 / 白名单 / SSRF 的拒绝被 http.Client 包成 url.Error，这里还原成对应哨兵保住 4xx。
		switch {
		case errors.Is(err, ErrInvalid):
			return PluginNetResponse{}, ErrInvalid
		case errors.Is(err, ErrPluginNetBlocked):
			return PluginNetResponse{}, ErrPluginNetBlocked
		case errors.Is(err, context.DeadlineExceeded), errors.Is(callCtx.Err(), context.DeadlineExceeded):
			return PluginNetResponse{}, fmt.Errorf("%w: timeout", ErrPluginNetFetchFailed)
		default:
			return PluginNetResponse{}, fmt.Errorf("%w: %v", ErrPluginNetFetchFailed, err)
		}
	}
	defer resp.Body.Close()

	contentType := resp.Header.Get("Content-Type")
	if !isTextContentType(contentType) {
		return PluginNetResponse{}, ErrPluginNetUnsupportedContentType
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, s.maxBytes))
	if err != nil {
		return PluginNetResponse{}, fmt.Errorf("%w: %v", ErrPluginNetFetchFailed, err)
	}
	// 日志：action=fetch / host / status / 耗时；不打印 cookie 等敏感头。
	logger.Info("plugin net fetch",
		"module", "service", "action", "fetch", "resource", "plugin-net",
		"plugin", pluginID, "host", parsed.Hostname(), "status", resp.StatusCode,
		"elapsed_ms", time.Since(start).Milliseconds())
	response := PluginNetResponse{
		Status:  resp.StatusCode,
		Headers: map[string]string{"content-type": contentType},
		Body:    string(body),
	}
	return response, nil
}

// checkTarget 校验目标 URL：scheme 仅 http/https、host 过白名单、解析 IP 不是私网 / loopback 等。
// allowPrivate=true（仅单测）时跳过 IP 检查（但仍校验 scheme + 白名单）。
func (s *PluginNetService) checkTarget(ctx context.Context, u *url.URL) error {
	if u.Scheme != "http" && u.Scheme != "https" {
		return ErrInvalid
	}
	host := u.Hostname()
	if host == "" {
		return ErrInvalid
	}
	if !hostAllowed(host, s.hosts) {
		return ErrInvalid
	}
	if s.allowPrivate {
		return nil
	}
	// 解析目标 IP，拒绝 loopback / private / link-local / ULA / unspecified / multicast。
	if ip := net.ParseIP(host); ip != nil {
		if isBlockedIP(ip) {
			return ErrPluginNetBlocked
		}
		return nil
	}
	ips, err := net.DefaultResolver.LookupIPAddr(ctx, host)
	if err != nil {
		return fmt.Errorf("%w: resolve %s failed", ErrPluginNetFetchFailed, host)
	}
	for _, ipAddr := range ips {
		if isBlockedIP(ipAddr.IP) {
			return ErrPluginNetBlocked
		}
	}
	return nil
}

// newClient 造一个只在本次抓取用的 http.Client：最多跟 3 次重定向，每次目标重新过 checkTarget。
// clientFor 选出网客户端：装了统一 ClientFactory 就按订阅（FeedID）解析代理，
// 否则退回简易客户端（env / 显式 proxyHosts 覆盖，供单测与独立部署）。
func (s *PluginNetService) clientFor(ctx context.Context, feedID int64) *http.Client {
	if s.clientFactory == nil {
		return s.newClient()
	}
	var client *http.Client
	if feedID > 0 {
		client = s.clientFactory.NewHTTPClientForFeed(ctx, feedID, s.timeout)
	} else {
		// 无订阅上下文（主题仓库、插件市场之类）：走全局档，且必须保留 smart:，
		// 否则智能代理会退化成强制代理（youtube 之外的目标也被推去海外节点）。
		client = s.clientFactory.NewHTTPClientGlobal(ctx, s.timeout)
	}
	client.CheckRedirect = s.checkRedirect
	return client
}

// checkRedirect 每跳重定向都重新做白名单 + SSRF 校验（防「先给公网、再 302 到内网」）。
func (s *PluginNetService) checkRedirect(next *http.Request, via []*http.Request) error {
	if len(via) >= pluginNetMaxRedirects {
		return fmt.Errorf("stopped after %d redirects", pluginNetMaxRedirects)
	}
	return s.checkTarget(next.Context(), next.URL)
}

func (s *PluginNetService) newClient() *http.Client {
	dialer := &net.Dialer{Timeout: 10 * time.Second, KeepAlive: 30 * time.Second}
	return &http.Client{
		Transport: &http.Transport{
			Proxy: func(req *http.Request) (*url.URL, error) {
				return s.proxyForHost(req.URL.Hostname()), nil
			},
			DialContext:           dialer.DialContext,
			TLSHandshakeTimeout:   10 * time.Second,
			ResponseHeaderTimeout: s.timeout,
			ExpectContinueTimeout: time.Second,
		},
		CheckRedirect: s.checkRedirect,
	}
}

// hostAllowed 主机后缀白名单：host == suffix 或 host 以 "."+suffix 结尾。
// 大小写不敏感；末尾的点先剥掉（FQDN 写法）。
func hostAllowed(host string, suffixes []string) bool {
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	for _, suffix := range suffixes {
		suffix = strings.ToLower(strings.TrimSuffix(suffix, "."))
		if suffix == "" {
			continue
		}
		if host == suffix || strings.HasSuffix(host, "."+suffix) {
			return true
		}
	}
	return false
}

// isBlockedIP SSRF 判定：loopback / private（含 ULA）/ link-local / unspecified / multicast 全部拒。
func isBlockedIP(ip net.IP) bool {
	return ip.IsLoopback() ||
		ip.IsPrivate() ||
		ip.IsLinkLocalUnicast() ||
		ip.IsLinkLocalMulticast() ||
		ip.IsUnspecified() ||
		ip.IsMulticast()
}

// isTextContentType 只回文本类（content-type 含 json / text / javascript）的 body。
func isTextContentType(contentType string) bool {
	ct := strings.ToLower(contentType)
	return strings.Contains(ct, "json") ||
		strings.Contains(ct, "text") ||
		strings.Contains(ct, "javascript")
}
