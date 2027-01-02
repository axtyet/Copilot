package service

import (
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/kue02/krss/sdk/plugin"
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
	// pluginNetTimeout 单次抓取整体超时：5 分钟。
	//
	// 原来的 20s 只够 40MiB 在 2MiB/s 以上的链路上跑完；主题商店导入要经这里下载最多 40MiB 的
	// VSIX（pluginNetMaxBytes 与插件侧 themeMaxVSIXBytes 都是 40MiB），按 512KiB/s 的慢链路要
	// ≈80s。这一层不能比宿主 → 插件的动作直调预算（sdk/plugin 的 remoteActionInvokeTimeout，
	// 5 分钟）短，否则「本来能成」的大包会先在这里被判超时；故与那一层取同一个 5 分钟。
	// 仍然是有界超时（不是无超时）：域名门禁 / SSRF / 大小上限 / 限速一概不动。
	pluginNetTimeout = 5 * time.Minute
	// pluginNetMaxBytes 响应体读取上限 40 MiB（K0 · F2）。
	// 文本沿用「超出截断、不报错」的既有语义（回 truncated=true）；二进制超限直接报错——
	// 悄悄截断的二进制（图片/压缩包）比报错更糟：插件拿到的是坏数据却不知道。
	pluginNetMaxBytes = 40 << 20
	// pluginNetMaxRedirects 最多跟随 3 次重定向，每次重定向目标都重新校验。
	pluginNetMaxRedirects = 3
	// pluginNetRatePerMinute / pluginNetBurst 普通插件单插件限速（令牌桶）：每分钟 60 次、突发 20 次。
	pluginNetRatePerMinute = 60
	pluginNetBurst         = 20
	// pluginNetRelaxedRatePerMinute / pluginNetRelaxedBurst 已授予 sync.source（订阅源）或
	// sync.source（订阅源）、translate.text（翻译通道）与 favorites.sync（收藏来源）权限的插件
	// 放宽到每分钟 600 次、突发 120：订阅源要轮询多个源、翻译插件一次正文翻译要发多段请求、
	// 收藏来源要批量拉取（例如一页 100 个 GitHub 仓库逐个补最新 release），普通评论插件那档会误伤正常刷新（§2.5 限速分支）。
	pluginNetRelaxedRatePerMinute = 600
	pluginNetRelaxedBurst         = 120
	// pluginNetCooldown 撞到限速后的冷却窗口：窗口内该插件的代抓一律拒。
	pluginNetCooldown = 5 * time.Second
	// pluginNetUpstreamCooldown 上游回 429 时的冷却（上游没给 Retry-After 时用）；Retry-After 上限见下。
	pluginNetUpstreamCooldown    = 30 * time.Second
	pluginNetMaxUpstreamCooldown = 60 * time.Second
	// pluginNetAuditSize 审计日志在内存里留多少条（最近的；给插件页排障用，不落库）。
	pluginNetAuditSize = 200
)

var (
	// ErrPluginNetRateLimited 插件代抓被限速 / 处于冷却窗口（429）。
	ErrPluginNetRateLimited = errors.New("插件代抓被限速")
	// ErrPluginNetTooLarge 二进制响应超过大小上限（413）。
	ErrPluginNetTooLarge = errors.New("插件代抓响应超过大小上限")
)

// PluginNetRateLimitError 限速 / 冷却的细节：还要等多久。
type PluginNetRateLimitError struct {
	RetryAfter time.Duration
}

func (e PluginNetRateLimitError) Error() string {
	return fmt.Sprintf("%s: %s 后重试", ErrPluginNetRateLimited, e.RetryAfter.Round(time.Second))
}

func (e PluginNetRateLimitError) Unwrap() error { return ErrPluginNetRateLimited }

// PluginNetAuditEntry 一条代抓审计记录（K0 · F2）。
type PluginNetAuditEntry struct {
	Time      string `json:"time"`
	Plugin    string `json:"plugin"`
	Host      string `json:"host"`
	Method    string `json:"method"`
	Status    int    `json:"status"`
	Bytes     int64  `json:"bytes"`
	ElapsedMs int64  `json:"elapsedMs"`
	// Outcome ok | denied | rate_limited | error
	Outcome string `json:"outcome"`
	Reason  string `json:"reason,omitempty"`
	// ViaUserHost 本次放行是否走「用户显式新增的主机」（受控私网）；审计据此区分声明主机与用户主机。
	ViaUserHost bool `json:"viaUserHost,omitempty"`
}

// permSyncSource 订阅源能力词（引用 SDK 常量，合并后与 A 树统一）。
const permSyncSource = plugin.PermissionSyncSource

// permTranslateText 翻译通道能力词（引用 SDK 常量）。
const permTranslateText = plugin.PermissionTranslateText

// pluginNetAllowedMethods 代抓允许的 HTTP 方法（§2.5：GET/POST/PUT/PATCH/DELETE/HEAD 全放开）。
var pluginNetAllowedMethods = map[string]bool{
	http.MethodGet:    true,
	http.MethodPost:   true,
	http.MethodPut:    true,
	http.MethodPatch:  true,
	http.MethodDelete: true,
	http.MethodHead:   true,
}

// basePluginNetRequestHeaders 基础请求头白名单：其余一律丢弃。
// 尤其是 Host —— 一律由目标 URL 决定，插件传的 Host 不在名单内，天然被丢弃。
// 站点特定的附加签名头（如知乎 x-zse-93 / x-zse-96）不再隐式放行：
// 由插件在 manifest.network.requestHeaders 里显式声明，宿主按声明合并（见 allowedRequestHeaders）。
var basePluginNetRequestHeaders = map[string]bool{
	"referer":         true,
	"user-agent":      true,
	"content-type":    true,
	"accept":          true,
	"accept-language": true,
	"origin":          true,
	// 允许插件自带 cookie：这是插件自己向第三方申请的匿名标识（例如 B 站的 buvid），
	// 不是宿主登录态。宿主从不往这里注入任何自己的 cookie/token，插件也读不到宿主
	// localStorage，所以不存在「借宿主身份」的通道。
	"cookie":           true,
	"x-requested-with": true,
}

// allowedRequestHeaders 本次代抓允许透传的请求头集合：基础白名单 + 插件在
// manifest.network.requestHeaders 里声明并通过校验的头。声明项再过一遍 SDK 归一化
// （小写 / 去重 / 剔除敏感逐跳与非法 token 名），宿主侧兜底，不信任磁盘 manifest 已归一化。
func allowedRequestHeaders(meta plugin.Meta) map[string]bool {
	allowed := make(map[string]bool, len(basePluginNetRequestHeaders))
	for name := range basePluginNetRequestHeaders {
		allowed[name] = true
	}
	if meta.Network != nil {
		for _, name := range plugin.NormalizeRequestHeaders(meta.Network.RequestHeaders) {
			allowed[name] = true
		}
	}
	return allowed
}

// PluginNetRequest 插件发起的一次代抓请求（对应 POST /api/plugins/:id/net 的 body）。
// 与 SDK 同源：线上形状只有一份定义（sdk/plugin.NetRequest），外部插件的 host 客户端用的是同一份。
type PluginNetRequest = plugin.NetRequest

// PluginNetResponse 代抓结果：status + content-type + body（不回其它响应头，避免泄漏）。
// 与 SDK 同源（sdk/plugin.NetResponse）。
type PluginNetResponse = plugin.NetResponse

// PluginNetService 插件网络代抓服务。
//
// 「是否允许私网 / loopback」做成可注入开关（默认拒绝）：生产恒为 false；
// 单测用 httptest 本地服务器时传 WithPluginNetAllowPrivate(true) 才能打到 127.0.0.1。
type PluginNetService struct {
	registry *plugin.Registry
	// allowPrivate 是否允许抓私网 / loopback —— **仅供单测**，生产恒为 false。
	allowPrivate bool
	// hosts 测试覆盖用：非空时替代 manifest 声明的 network.hosts（WithPluginNetHosts）。
	// 生产恒为空，允许集只认插件自己的 manifest。
	hosts    []string
	timeout  time.Duration
	maxBytes int64
	// proxyURL 出网代理（可选；只在 proxyHosts 命中的目标上使用，其余目标直连）。
	// 用途：本机/内网访问 youtube 需要走本地代理，而 bilibili 等国内站点直连更快更稳。
	proxyURL *url.URL
	// proxyHosts 使用代理的目标主机后缀（默认 youtube 家族）。
	proxyHosts []string
	// clientFactory 统一出网客户端工厂（与 RSS 抓取同一套代理配置，含智能档域记忆）。
	// 装上之后优先用它按订阅解析代理；env / WithPluginNetProxy 仅作无工厂时的兜底（单测/运维）。
	clientFactory *network.ClientFactory
	// authorize 逐域名授权门（K0 · F2/F3）：能力词 network + 逐域名授权，两道都要过。
	// nil = 没接授权存储，沿用「manifest 声明即放行」。
	authorize PluginNetAuthorizer
	// userHosts 读取某插件「用户显式放行主机」（迁移 82 表，归一化后的完整 origin 列表）。
	// nil = 不读用户主机（测试路径）。受控私网目标仅当 origin 精确命中这里才放行。
	userHosts func(ctx context.Context, pluginID string) []string
	// permissionProbe 判断某插件是否已授予某能力词；用于限速放宽分支（sync.source / translate.text）。
	// nil = 不探测，一律走普通档。
	permissionProbe func(ctx context.Context, pluginID, perm string) bool
	// 限速与冷却（K0 · F2）。
	ratePerMinute int
	burst         int
	cooldown      time.Duration
	limiters      map[string]*pluginNetLimiter
	limiterMu     sync.Mutex
	// 审计日志（K0 · F2）：最近的记录留在内存里（环形），同时每条写一条结构化日志。
	audit   []PluginNetAuditEntry
	auditMu sync.Mutex
	// lookupIP 解析主机名（缺省 = 系统解析器）。**仅供单测**替换，用来模拟
	// 「checkTarget 查到的记录是公网、拨号期却连上私网」（DNS rebinding）。生产不装。
	lookupIP func(ctx context.Context, host string) ([]net.IPAddr, error)
}

// PluginNetAuthorizer 出网授权门：返回 nil = 放行；返回错误 = 拒绝（service 层的授权哨兵）。
// origin 是本次请求的规范来源（scheme://host[:port]），供授权门识别用户显式主机。
type PluginNetAuthorizer func(ctx context.Context, pluginID, host, origin string) error

// pluginNetLimiter 单插件的令牌桶 + 冷却窗口。
type pluginNetLimiter struct {
	tokens       float64
	last         time.Time
	cooldownTill time.Time
	seeded       bool
}

// PluginNetOption 可选装配（便于单测注入白名单 / 超时 / 大小 / 允许私网）。
type PluginNetOption func(*PluginNetService)

// WithPluginNetAllowPrivate 允许抓私网 / loopback —— **仅供单测** 用 httptest 本地服务器。
func WithPluginNetAllowPrivate(allow bool) PluginNetOption {
	return func(s *PluginNetService) { s.allowPrivate = allow }
}

// WithPluginNetHosts 覆盖主机白名单（**仅供单测**把本地测试服务器域名放进来）。
// 生产不装；装了它就等于绕过 manifest 的 network.hosts。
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

// WithPluginNetAuthorizer 接上逐域名授权门（K0 · F2/F3）。
func WithPluginNetAuthorizer(fn PluginNetAuthorizer) PluginNetOption {
	return func(s *PluginNetService) { s.authorize = fn }
}

// WithPluginNetUserHostsProvider 注入「用户显式放行主机」读取源（迁移 82 表）。
// 返回归一化后的完整 origin 列表；nil = 不读用户主机（测试路径）。
func WithPluginNetUserHostsProvider(fn func(ctx context.Context, pluginID string) []string) PluginNetOption {
	return func(s *PluginNetService) { s.userHosts = fn }
}

// WithPluginNetPermissionProbe 注入「某插件是否已授予某能力词」的探测；用于限速放宽分支。
func WithPluginNetPermissionProbe(fn func(ctx context.Context, pluginID, perm string) bool) PluginNetOption {
	return func(s *PluginNetService) { s.permissionProbe = fn }
}

// WithPluginNetResolver 覆盖主机名解析（**仅供单测**模拟 DNS rebinding：checkTarget 看到公网记录，
// 拨号期却连上私网）。生产不装，缺省走系统解析器。
func WithPluginNetResolver(fn func(ctx context.Context, host string) ([]net.IPAddr, error)) PluginNetOption {
	return func(s *PluginNetService) { s.lookupIP = fn }
}

// WithPluginNetRateLimit 覆盖限速（每分钟次数 / 突发）。非正数 = 用默认值。
func WithPluginNetRateLimit(perMinute, burst int) PluginNetOption {
	return func(s *PluginNetService) {
		if perMinute > 0 {
			s.ratePerMinute = perMinute
		}
		if burst > 0 {
			s.burst = burst
		}
	}
}

// WithPluginNetCooldown 覆盖撞到限速后的冷却窗口。
func WithPluginNetCooldown(d time.Duration) PluginNetOption {
	return func(s *PluginNetService) {
		if d > 0 {
			s.cooldown = d
		}
	}
}

// NewPluginNetService 构造代抓服务；缺省拒绝私网、不内置主机白名单（按 manifest 声明）、5 分钟超时、40 MiB 上限。
func NewPluginNetService(registry *plugin.Registry, opts ...PluginNetOption) *PluginNetService {
	s := &PluginNetService{
		registry:      registry,
		timeout:       pluginNetTimeout,
		maxBytes:      pluginNetMaxBytes,
		proxyHosts:    defaultPluginNetProxyHosts,
		ratePerMinute: pluginNetRatePerMinute,
		burst:         pluginNetBurst,
		cooldown:      pluginNetCooldown,
		limiters:      map[string]*pluginNetLimiter{},
		lookupIP:      net.DefaultResolver.LookupIPAddr,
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
// → 本次允许主机集（manifest.network.hosts；空 = 400）→ 解析 request（method / scheme / 白名单 / SSRF）
// → 逐域名授权（K0 · F2/F3）→ 限速与冷却（429）→ 发请求（跟随≤3 次重定向，每跳重新校验）
// → 文本截断到上限 / 二进制 base64（超限 413）；全程记审计。
func (s *PluginNetService) Fetch(ctx context.Context, pluginID string, req PluginNetRequest) (out PluginNetResponse, err error) {
	start := time.Now()
	entry := PluginNetAuditEntry{
		Time: start.UTC().Format(time.RFC3339), Plugin: pluginID,
		Method: strings.ToUpper(strings.TrimSpace(req.Method)), Outcome: "denied",
	}
	if entry.Method == "" {
		entry.Method = http.MethodGet
	}
	defer func() {
		entry.ElapsedMs = time.Since(start).Milliseconds()
		entry.Status = out.Status
		entry.Bytes = out.Size
		switch {
		case err == nil:
			entry.Outcome = "ok"
		case errors.Is(err, ErrPluginNetRateLimited):
			entry.Outcome = "rate_limited"
			entry.Reason = err.Error()
		case errors.Is(err, ErrPluginNetFetchFailed), errors.Is(err, ErrPluginNetTooLarge):
			entry.Outcome = "error"
			entry.Reason = err.Error()
		default:
			entry.Reason = err.Error()
		}
		s.recordAudit(entry)
	}()

	// 三道门：插件在不在 → 开没开 → 有没有 network 权限。
	meta, ok := s.registry.Meta(pluginID)
	if !ok {
		return out, ErrPluginNotFound
	}
	if !s.registry.Enabled(pluginID) {
		return out, ErrPluginDisabled
	}
	if !plugin.DeclaresPermission(meta, plugin.PermissionNetwork) {
		return out, ErrPluginNoNetworkPermission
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
	if !pluginNetAllowedMethods[method] {
		return out, ErrInvalid
	}
	parsed, err := url.Parse(strings.TrimSpace(req.URL))
	if err != nil {
		return out, ErrInvalid
	}
	// scheme 先判：ftp 之类与「插件有没有声明 hosts」无关，一律 ErrInvalid。
	if parsed.Scheme != "http" && parsed.Scheme != "https" {
		return out, ErrInvalid
	}
	entry.Host = parsed.Hostname()

	// 用户显式放行主机（迁移 82 表，归一化完整 origin）；与 manifest 声明主机是两套允许集。
	userHosts := s.listUserHosts(ctx, pluginID)
	origin := pluginNetOriginOf(parsed)
	// 审计区分是否走用户主机放行。
	entry.ViaUserHost = pluginNetOriginExactMatch(origin, userHosts)

	// 代抓允许集只认插件自己的 manifest（network.hosts）；宿主不再按 id 内置白名单。
	// WithPluginNetHosts 只给单测覆盖，生产不装。声明主机与用户主机都为空 = 该插件不能代抓。
	allowedHosts := s.allowedHosts(meta)
	if len(allowedHosts) == 0 && len(userHosts) == 0 {
		return out, ErrPluginNetHostsRequired
	}
	// 逐域名授权（K0 · F2/F3）：声明 ≠ 授权，能力词 network 与该域名都要在插件页被授过。
	if s.authorize != nil {
		if err := s.authorize(ctx, pluginID, parsed.Hostname(), origin); err != nil {
			return out, err
		}
	}
	if err := s.checkTarget(ctx, parsed, allowedHosts, userHosts); err != nil {
		return out, err
	}
	// 限速与冷却（K0 · F2）：sync.source / translate.text 已授权的插件放宽额度，其余走普通档。
	ratePerMinute, burst := s.ratePerMinute, s.burst
	if s.permissionProbe != nil && (s.permissionProbe(ctx, pluginID, permSyncSource) ||
		s.permissionProbe(ctx, pluginID, permTranslateText) ||
		s.permissionProbe(ctx, pluginID, plugin.PermissionFavoritesSync)) {
		ratePerMinute, burst = pluginNetRelaxedRatePerMinute, pluginNetRelaxedBurst
	}
	if retryAfter, allowed := s.limiterFor(pluginID).allow(start, ratePerMinute, burst, s.cooldown); !allowed {
		return out, PluginNetRateLimitError{RetryAfter: retryAfter}
	}

	// body 对写方法生效（GET/HEAD 的 body 按 HTTP 语义忽略）。
	var bodyReader io.Reader
	if (method == http.MethodPost || method == http.MethodPut || method == http.MethodPatch) && req.Body != "" {
		bodyReader = strings.NewReader(req.Body)
	}
	httpReq, err := http.NewRequest(method, parsed.String(), bodyReader)
	if err != nil {
		return out, fmt.Errorf("%w: %v", ErrPluginNetFetchFailed, err)
	}
	// 请求头白名单：只透传基础白名单 + 插件声明的附加头；其余（含 Host）丢弃。
	allowedHeaders := allowedRequestHeaders(meta)
	for name, value := range req.Headers {
		lower := strings.ToLower(strings.TrimSpace(name))
		if !allowedHeaders[lower] {
			continue
		}
		httpReq.Header.Set(lower, value)
	}

	callCtx, cancel := context.WithTimeout(ctx, s.timeout)
	defer cancel()
	// 连接守卫（审查 P2-6）：统一出网工厂的每条腿（直连 / HTTP 代理 / SOCKS / 智能档）建连成功后
	// 都对**实际连上的**远端再复核一次，堵住「checkTarget 通过之后、拨号之前」的 DNS rebinding 窗口。
	// 挂在请求 context 上：重定向每一跳的请求都继承同一个 context，所以每一跳的连接都会被复核。
	// 用户显式主机放行标记随 context 传给守卫：拨号期复核到私网/回环时，该 origin 已被用户放行才放行。
	callCtx = withNetUserAllowed(callCtx, entry.ViaUserHost)
	callCtx = network.WithConnGuard(callCtx, s.guardConn)
	httpReq = httpReq.WithContext(callCtx)

	resp, err := s.clientFor(callCtx, pluginID, req.FeedID, allowedHosts, userHosts).Do(httpReq)
	if err != nil {
		// 重定向 / 白名单 / SSRF 的拒绝被 http.Client 包成 url.Error，这里还原成对应哨兵保住 4xx。
		switch {
		case errors.Is(err, ErrInvalid):
			return out, ErrInvalid
		case errors.Is(err, ErrPluginNetBlocked):
			return out, ErrPluginNetBlocked
		case errors.Is(err, ErrPluginCapabilityNotGranted):
			return out, ErrPluginCapabilityNotGranted
		case errors.Is(err, ErrPluginHostNotGranted):
			return out, ErrPluginHostNotGranted
		case errors.Is(err, context.DeadlineExceeded), errors.Is(callCtx.Err(), context.DeadlineExceeded):
			return out, fmt.Errorf("%w: timeout", ErrPluginNetFetchFailed)
		default:
			return out, fmt.Errorf("%w: %v", ErrPluginNetFetchFailed, err)
		}
	}
	defer resp.Body.Close()

	contentType := resp.Header.Get("Content-Type")
	wantBase64 := strings.EqualFold(strings.TrimSpace(req.ResponseEncoding), "base64")
	if !wantBase64 && !isTextContentType(contentType) {
		return out, ErrPluginNetUnsupportedContentType
	}
	// 上游 429：该插件进入冷却（按 Retry-After，封顶 60s）。
	if resp.StatusCode == http.StatusTooManyRequests {
		s.limiterFor(pluginID).cool(start, upstreamCooldown(resp.Header.Get("Retry-After")))
	}
	payload, err := io.ReadAll(io.LimitReader(resp.Body, s.maxBytes+1))
	if err != nil {
		return out, fmt.Errorf("%w: %v", ErrPluginNetFetchFailed, err)
	}
	// 日志：action=fetch / host / status / 耗时；不打印 cookie 等敏感头。
	logger.Info("plugin net fetch",
		"module", "service", "action", "fetch", "resource", "plugin-net",
		"plugin", pluginID, "host", parsed.Hostname(), "status", resp.StatusCode,
		"elapsed_ms", time.Since(start).Milliseconds())
	truncated := false
	if int64(len(payload)) > s.maxBytes {
		if wantBase64 {
			return out, fmt.Errorf("%w: %d 字节上限", ErrPluginNetTooLarge, s.maxBytes)
		}
		payload = payload[:s.maxBytes]
		truncated = true
	}
	out = PluginNetResponse{
		Status:      resp.StatusCode,
		Headers:     map[string]string{"content-type": contentType},
		ContentType: contentType,
		Size:        int64(len(payload)),
		Truncated:   truncated,
		Encoding:    "text",
	}
	if wantBase64 {
		out.Encoding = "base64"
		out.BodyBase64 = base64.StdEncoding.EncodeToString(payload)
	} else {
		out.Body = string(payload)
	}
	return out, nil
}

// limiterFor 取（或建）某个插件的限速器。
func (s *PluginNetService) limiterFor(pluginID string) *pluginNetLimiter {
	s.limiterMu.Lock()
	defer s.limiterMu.Unlock()
	if s.limiters == nil {
		s.limiters = map[string]*pluginNetLimiter{}
	}
	limiter, ok := s.limiters[pluginID]
	if !ok {
		limiter = &pluginNetLimiter{tokens: float64(s.burst), last: time.Now()}
		s.limiters[pluginID] = limiter
	}
	return limiter
}

// allow 令牌桶 + 冷却：返回（还要等多久, 是否放行）。撞到限速即进入冷却窗口。
func (l *pluginNetLimiter) allow(now time.Time, ratePerMinute, burst int, cooldown time.Duration) (time.Duration, bool) {
	if now.Before(l.cooldownTill) {
		return l.cooldownTill.Sub(now), false
	}
	if burst <= 0 {
		burst = pluginNetBurst
	}
	if ratePerMinute <= 0 {
		ratePerMinute = pluginNetRatePerMinute
	}
	// 令牌桶首次取用按本次有效突发额度初始化（放宽档 120 / 普通档 20）；
	// 不能在构造器写死默认突发，否则放宽档拿到的初始池子仍是普通档大小。
	if !l.seeded {
		l.tokens = float64(burst)
		l.seeded = true
	}
	if !l.last.IsZero() {
		elapsed := now.Sub(l.last).Seconds()
		if elapsed > 0 {
			l.tokens += elapsed * float64(ratePerMinute) / 60
		}
	}
	if l.tokens > float64(burst) {
		l.tokens = float64(burst)
	}
	l.last = now
	if l.tokens >= 1 {
		l.tokens--
		return 0, true
	}
	l.cooldownTill = now.Add(cooldown)
	return cooldown, false
}

// cool 进入冷却窗口直到 until。
func (l *pluginNetLimiter) cool(now time.Time, d time.Duration) {
	if until := now.Add(d); until.After(l.cooldownTill) {
		l.cooldownTill = until
	}
}

// upstreamCooldown 上游 429 的冷却时长：有 Retry-After（秒）按它来，封顶 60s；否则 30s。
func upstreamCooldown(retryAfter string) time.Duration {
	if secs, err := strconv.Atoi(strings.TrimSpace(retryAfter)); err == nil && secs > 0 {
		d := time.Duration(secs) * time.Second
		if d > pluginNetMaxUpstreamCooldown {
			return pluginNetMaxUpstreamCooldown
		}
		return d
	}
	return pluginNetUpstreamCooldown
}

// recordAudit 记一条审计（内存环形 + 结构化日志）。日志不打印 cookie 等敏感头。
func (s *PluginNetService) recordAudit(entry PluginNetAuditEntry) {
	s.auditMu.Lock()
	s.audit = append(s.audit, entry)
	if len(s.audit) > pluginNetAuditSize {
		s.audit = append([]PluginNetAuditEntry(nil), s.audit[len(s.audit)-pluginNetAuditSize:]...)
	}
	s.auditMu.Unlock()
	if entry.Outcome == "ok" {
		logger.Info("plugin net fetch",
			"module", "service", "action", "fetch", "resource", "plugin-net",
			"plugin", entry.Plugin, "host", entry.Host, "method", entry.Method, "status", entry.Status,
			"bytes", entry.Bytes, "elapsed_ms", entry.ElapsedMs)
		return
	}
	logger.Warn("plugin net fetch denied",
		"module", "service", "action", "fetch", "resource", "plugin-net",
		"plugin", entry.Plugin, "host", entry.Host, "method", entry.Method, "status", entry.Status,
		"outcome", entry.Outcome, "reason", entry.Reason, "elapsed_ms", entry.ElapsedMs)
}

// Audit 最近的代抓审计记录（新的在前；pluginID 为空 = 全部），最多 limit 条。
func (s *PluginNetService) Audit(pluginID string, limit int) []PluginNetAuditEntry {
	if limit <= 0 {
		limit = 50
	}
	s.auditMu.Lock()
	defer s.auditMu.Unlock()
	out := make([]PluginNetAuditEntry, 0, limit)
	for i := len(s.audit) - 1; i >= 0 && len(out) < limit; i-- {
		if pluginID != "" && s.audit[i].Plugin != pluginID {
			continue
		}
		out = append(out, s.audit[i])
	}
	return out
}

// allowedHosts 本次抓取的允许主机集：单测覆盖优先，否则取 manifest 的 network.hosts。
func (s *PluginNetService) allowedHosts(meta plugin.Meta) []string {
	if len(s.hosts) > 0 {
		return s.hosts
	}
	if meta.Network == nil {
		return nil
	}
	return plugin.NormalizeHosts(meta.Network.Hosts)
}

// listUserHosts 取某插件的用户显式放行主机（归一化完整 origin）；provider 未装或为空返回 nil。
func (s *PluginNetService) listUserHosts(ctx context.Context, pluginID string) []string {
	if s.userHosts == nil {
		return nil
	}
	hosts := s.userHosts(ctx, pluginID)
	if len(hosts) == 0 {
		return nil
	}
	out := make([]string, 0, len(hosts))
	for _, h := range hosts {
		if h = strings.TrimSpace(h); h != "" {
			out = append(out, h)
		}
	}
	return out
}

// checkTarget 校验目标 URL：scheme 仅 http/https、host 过本次允许集（manifest 后缀 ∪ 用户精确 origin）、
// 解析 IP 不是私网 / loopback 等。allowPrivate=true（仅单测）时跳过 IP 检查（但仍校验 scheme + 允许主机集）。
//
// 直连腿与代理腿都在出网前过这一层：代理腿上宿主只看到代理主机 IP，看不到代理最终连上的
// 目标 IP（见 guardConn 与 security.md §4），所以这里的「宿主本地解析 + 逐个校验」是代理腿
// 能落地的唯一前置 SSRF 缓解；拨号期复核只对直连腿有效，代理腿的 rebinding 窗口是残留边界。
func (s *PluginNetService) checkTarget(ctx context.Context, u *url.URL, hosts, userHosts []string) error {
	if u.Scheme != "http" && u.Scheme != "https" {
		return ErrInvalid
	}
	host := u.Hostname()
	if host == "" {
		return ErrInvalid
	}
	origin := pluginNetOriginOf(u)
	if !hostAllowed(host, hosts) && !pluginNetOriginExactMatch(origin, userHosts) {
		return ErrInvalid
	}
	if s.allowPrivate {
		return nil
	}
	return s.checkHostIPs(ctx, host, origin, userHosts)
}

// checkHostIPs 对目标 hostname 做宿主本地解析并逐个校验：
//   - 云元数据地址（169.254.169.254 / 169.254.170.2 / fd00:ec2::254）永远拒绝，即使 origin 在用户主机里；
//   - 其余 loopback / private / link-local / ULA / unspecified / multicast 及保留段，仅当请求
//     origin 精确命中用户显式主机才放行；
//   - 多 IP 必须全部满足（fail-closed，避免多 A 记录混入内网）。
//
// IP 字面量直接判定；域名走解析器，解析失败按 fail-closed 拒绝（不把「查不到」当成公网放行）。
func (s *PluginNetService) checkHostIPs(ctx context.Context, host, origin string, userHosts []string) error {
	userAllowed := pluginNetOriginExactMatch(origin, userHosts)
	if ip := net.ParseIP(host); ip != nil {
		return checkIP(ip, userAllowed)
	}
	lookup := s.lookupIP
	if lookup == nil {
		lookup = net.DefaultResolver.LookupIPAddr
	}
	ips, err := lookup(ctx, host)
	if err != nil {
		return fmt.Errorf("%w: resolve %s failed", ErrPluginNetFetchFailed, host)
	}
	if len(ips) == 0 {
		return fmt.Errorf("%w: resolve %s returned no records", ErrPluginNetFetchFailed, host)
	}
	for _, ipAddr := range ips {
		if err := checkIP(ipAddr.IP, userAllowed); err != nil {
			return err
		}
	}
	return nil
}

// checkIP 单条 IP 判定：元数据永拒；被 IsBlockedIP 判为受限的地址仅用户放行 origin 可过。
func checkIP(ip net.IP, userAllowed bool) error {
	if isPluginMetadataIP(ip) {
		return fmt.Errorf("%w: metadata %s", ErrPluginNetBlocked, ip.String())
	}
	if isBlockedIP(ip) && !userAllowed {
		return ErrPluginNetBlocked
	}
	return nil
}

// clientFor 选出网客户端：装了统一 ClientFactory 就按订阅（FeedID）解析代理，
// 否则退回简易客户端（env / 显式 proxyHosts 覆盖，供单测与独立部署）。
// 两种客户端都挂同一份本次允许主机集做重定向校验。
func (s *PluginNetService) clientFor(ctx context.Context, pluginID string, feedID int64, hosts, userHosts []string) *http.Client {
	if s.clientFactory == nil {
		return s.newClient(pluginID, hosts, userHosts)
	}
	var client *http.Client
	if feedID > 0 {
		client = s.clientFactory.NewHTTPClientForFeed(ctx, feedID, s.timeout)
	} else {
		// 无订阅上下文（主题仓库、插件市场之类）：走全局档，且必须保留 smart:，
		// 否则智能代理会退化成强制代理（youtube 之外的目标也被推去海外节点）。
		client = s.clientFactory.NewHTTPClientGlobal(ctx, s.timeout)
	}
	client.CheckRedirect = s.checkRedirect(pluginID, hosts, userHosts)
	return client
}

// checkRedirect 每跳重定向都按**本次抓取的同一份允许集** 重新做白名单 + SSRF 校验
// （防「先给公网、再 302 到内网 / 未声明主机」），并重新过一遍逐域名授权
// （防「先给已授权域名、再 302 到声明了但没授权的域名」）。
func (s *PluginNetService) checkRedirect(pluginID string, hosts, userHosts []string) func(*http.Request, []*http.Request) error {
	return func(next *http.Request, via []*http.Request) error {
		if len(via) >= pluginNetMaxRedirects {
			return fmt.Errorf("stopped after %d redirects", pluginNetMaxRedirects)
		}
		nextOrigin := pluginNetOriginOf(next.URL)
		if s.authorize != nil {
			if err := s.authorize(next.Context(), pluginID, next.URL.Hostname(), nextOrigin); err != nil {
				return err
			}
		}
		return s.checkTarget(next.Context(), next.URL, hosts, userHosts)
	}
}

func (s *PluginNetService) newClient(pluginID string, hosts, userHosts []string) *http.Client {
	dialer := &net.Dialer{Timeout: 10 * time.Second, KeepAlive: 30 * time.Second}
	// 拨的是代理时不复核 SSRF：用户自己的代理常在 127.0.0.1 / 192.168.x.x，那是他主动配的出网通道，
	// 不是插件借它去摸内网。Transport 先问 Proxy(req) 再拨号，所以这里记下本次见过的代理主机，拨号时对号入座。
	var seenProxyHosts sync.Map
	return &http.Client{
		Transport: &http.Transport{
			Proxy: func(req *http.Request) (*url.URL, error) {
				proxy := s.proxyForHost(req.URL.Hostname())
				if proxy != nil {
					seenProxyHosts.Store(strings.ToLower(proxy.Hostname()), struct{}{})
				}
				return proxy, nil
			},
			DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
				conn, err := dialer.DialContext(ctx, network, addr)
				if err != nil {
					return nil, err
				}
				// 这条简易客户端没有工厂层的「直连腿 / 代理腿」之分，拨的是不是代理按记下的代理主机对号入座。
				viaProxy := false
				if host, _, splitErr := net.SplitHostPort(addr); splitErr == nil {
					_, viaProxy = seenProxyHosts.Load(strings.ToLower(host))
				}
				if err := s.guardConn(ctx, network, addr, conn, viaProxy); err != nil {
					_ = conn.Close()
					return nil, err
				}
				return conn, nil
			},
			TLSHandshakeTimeout:   10 * time.Second,
			ResponseHeaderTimeout: s.timeout,
			ExpectContinueTimeout: time.Second,
		},
		CheckRedirect: s.checkRedirect(pluginID, hosts, userHosts),
	}
}

// netUserAllowedKey 把「本次请求 origin 已被用户显式主机放行」标记挂到 context 上，供连接守卫读取。
type netUserAllowedKey struct{}

// withNetUserAllowed 把用户放行标记写入 context。
func withNetUserAllowed(ctx context.Context, allowed bool) context.Context {
	return context.WithValue(ctx, netUserAllowedKey{}, allowed)
}

// netUserAllowedFromContext 读回用户放行标记；缺省 false。
func netUserAllowedFromContext(ctx context.Context) bool {
	allowed, _ := ctx.Value(netUserAllowedKey{}).(bool)
	return allowed
}

// guardConn 连接守卫（审查 P2-6）：checkTarget 通过之后到真正连上之间，DNS 记录可能已经被换成
// 私网地址（rebinding）。这里对**实际连上的 IP** 再跑一次 isBlockedIP，与 checkTarget 共用同一函数。
// 拨的是代理主机时放行（那是用户自己配的出网通道，不是插件借它去摸内网）。
// allowPrivate（仅单测）时与 checkTarget 一致地跳过；受控私网目标（用户显式主机放行）拨号期复核也放行。
// 云元数据地址即使在用户主机里也仍拒绝。
//
// 形状就是 network.ConnGuard：简易客户端（newClient）与统一出网工厂（WithPluginNetClientFactory）
// 两条路径共用这一份判定，区别只在「这条连接是不是拨给代理的」由谁告诉它。
var _ network.ConnGuard = (&PluginNetService{}).guardConn

func (s *PluginNetService) guardConn(ctx context.Context, _ string, _ string, conn net.Conn, viaProxy bool) error {
	if s.allowPrivate || viaProxy {
		return nil
	}
	remote, ok := conn.RemoteAddr().(*net.TCPAddr)
	if !ok || remote == nil {
		return nil
	}
	ip := remote.IP
	if isPluginMetadataIP(ip) {
		return fmt.Errorf("%w: dial-time metadata %s", ErrPluginNetBlocked, ip)
	}
	if isBlockedIP(ip) && !netUserAllowedFromContext(ctx) {
		return fmt.Errorf("%w: dial-time address %s", ErrPluginNetBlocked, ip)
	}
	return nil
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
		// "*" = 任意主机：给「实例地址由用户填写」的插件（Bark、自建 RSSHub）用，
		// 安装确认弹窗会显示「任意主机」，和 permissions 一样是声明 + 用户点头。
		if suffix == "*" {
			return true
		}
		if host == suffix || strings.HasSuffix(host, "."+suffix) {
			return true
		}
	}
	return false
}

// isBlockedIP SSRF 判定统一复用 pkg/network.IsBlockedIP（/net 代抓与 readability 出网同一套保留网段）。
func isBlockedIP(ip net.IP) bool {
	return network.IsBlockedIP(ip)
}

// isTextContentType 判定响应体是否可按文本读取：
//   - 空 Content-Type 放行：常见于 204/205/304 等无 body 响应（Miniflux 回写即返回 204 且不带 Content-Type）；
//   - 显式二进制类型（image/audio/video、octet-stream）拒绝；
//   - 其余按含 json / text / javascript 判定。
func isTextContentType(contentType string) bool {
	ct := strings.ToLower(strings.TrimSpace(strings.SplitN(contentType, ";", 2)[0]))
	if ct == "" {
		return true
	}
	if strings.HasPrefix(ct, "image/") ||
		strings.HasPrefix(ct, "audio/") ||
		strings.HasPrefix(ct, "video/") ||
		strings.HasPrefix(ct, "application/octet-stream") {
		return false
	}
	return strings.Contains(ct, "json") ||
		strings.Contains(ct, "text") ||
		strings.Contains(ct, "javascript")
}
