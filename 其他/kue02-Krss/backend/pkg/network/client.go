package network

import (
	"context"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/Noooste/azuretls-client"
	tls "github.com/Noooste/utls"
	"golang.org/x/net/proxy"

	"krss/backend/pkg/logger"
)

// ProxyProvider provides proxy configuration.
// This interface is defined here to avoid import cycles with service package.
type ProxyProvider interface {
	GetProxyURL(ctx context.Context) string
}

// SourceProxyProvider 按来源（订阅）解析生效的代理 URL —— 代理按来源生效（用户 14 批）。
// 由 service 层实现（内部走「订阅 → 文件夹父级链 → 全局」）；这里只声明形状，避免 pkg/network 依赖业务包。
//
// 第二个返回值为 false 表示解析不出来（库里查不到等），调用方应退回 GetProxyURL() 的老行为。
// 注意：实现必须**每轮现读**，这里不做任何缓存 —— 改完设置要立刻生效。
type SourceProxyProvider interface {
	ProxyURLForFeed(ctx context.Context, feedID int64) (string, bool)
}

// GlobalProxyProvider 全局生效代理（智能档需带 smart: 前缀）。可选实现：
// 实现了就用它给 feed=0 的全局调用保留智能档，不再退化成「强制代理」。
type GlobalProxyProvider interface {
	GlobalProxyURL(ctx context.Context) (string, bool)
}

// IPStackProvider provides IP stack preference.
type IPStackProvider interface {
	GetIPStack(ctx context.Context) string
}

// ClientFactory creates HTTP clients with proxy configuration.
type ClientFactory struct {
	proxyProvider   ProxyProvider
	ipStackProvider IPStackProvider
	sourceProxy     SourceProxyProvider // 按来源（订阅）取代理；nil = 老行为（只用全局那份）
	domainMemory    DomainMemory        // 智能代理的域记忆（50 批 2.2）；nil = 不学习不查询
	testTransport   http.RoundTripper   // For testing only
	testHTTPClient  *http.Client        // For testing only
	// ssrfGuardDisabledForTest 仅供测试直连本地 httptest 服务；生产构造路径永不置位。
	ssrfGuardDisabledForTest bool

	// mediaTransports 媒体下发专用的长连接 transport 缓存（key = 代理URL + IP 栈）。
	// 只给 NewMediaHTTPClient 用；普通 NewHTTPClient 仍是一次性 transport，行为不变。
	mediaTransports sync.Map
}

// NewClientFactory creates a new client factory.
func NewClientFactory(proxyProvider ProxyProvider, ipStackProvider IPStackProvider) *ClientFactory {
	return &ClientFactory{proxyProvider: proxyProvider, ipStackProvider: ipStackProvider}
}

// WithSourceProxy 装上「按来源取代理」的解析器（链式，构造处一行搞定）。
// 刻意不缓存：每次建客户端都问一次解析器 —— 「改完设置要立刻生效」（11-20 的规矩）。
func (f *ClientFactory) WithSourceProxy(provider SourceProxyProvider) *ClientFactory {
	f.sourceProxy = provider
	return f
}

// WithDomainMemory 装上智能代理的域记忆（50 批 2.2；nil = 卸掉）。
func (f *ClientFactory) WithDomainMemory(memory DomainMemory) *ClientFactory {
	f.domainMemory = memory
	return f
}

// NewClientFactoryForTest creates a client factory that uses the given http.Client for testing.
// This is only for use in tests.
func NewClientFactoryForTest(client *http.Client) *ClientFactory {
	noop := &noopProvider{}
	return &ClientFactory{
		proxyProvider:   noop,
		ipStackProvider: noop,
		testHTTPClient:  client,
	}
}

// noopProvider returns empty/default values.
type noopProvider struct{}

func (p *noopProvider) GetProxyURL(ctx context.Context) string {
	return ""
}

func (p *noopProvider) GetIPStack(ctx context.Context) string {
	return "default"
}

// NewHTTPClient creates a standard http.Client with proxy configuration.
func (f *ClientFactory) NewHTTPClient(ctx context.Context, timeout time.Duration) *http.Client {
	// For testing: return the injected client
	if f.testHTTPClient != nil {
		return f.testHTTPClient
	}

	client := &http.Client{Timeout: timeout}

	// For testing: use injected transport
	if f.testTransport != nil {
		client.Transport = f.testTransport
		return client
	}

	ipStack := f.getIPStack(ctx)
	if provider, ok := f.routeProvider(); ok {
		client.Transport = f.newRouteTransport(provider, 0, false, 0, ipStack)
		return client
	}
	proxyURL := f.proxyProvider.GetProxyURL(ctx)
	client.Transport = f.newTransport(proxyURL, ipStack)

	return client
}

// NewHTTPClientWithForcedProxy 创建一个「强制走指定代理」的 http.Client：
// 不经过域名规则 / 订阅代理 / 全局智能档（直连探测 + 域记忆），每一跳都固定走 proxyURL。
// 用于「更新包使用代理下载」—— 智能档下 github.com 直连可达但很慢，需要显式强制走代理。
// proxyURL 为空或格式非法时返回错误，绝不静默退化成直连。
func (f *ClientFactory) NewHTTPClientWithForcedProxy(ctx context.Context, proxyURL string, timeout time.Duration) (*http.Client, error) {
	forced := strings.TrimPrefix(strings.TrimSpace(proxyURL), smartMarker)
	if forced == "" {
		return nil, fmt.Errorf("forced proxy url is empty")
	}
	parsed, err := url.Parse(forced)
	if err != nil || parsed.Host == "" || parsed.Hostname() == "" {
		return nil, fmt.Errorf("invalid forced proxy url: %q", proxyURL)
	}
	switch strings.ToLower(parsed.Scheme) {
	case "http", "https", "socks", "socks5", "socks5h":
	default:
		return nil, fmt.Errorf("unsupported forced proxy scheme %q", parsed.Scheme)
	}

	// For testing: return the injected client（仅在校验通过后，非法代理 URL 仍然报错）
	if f.testHTTPClient != nil {
		return f.testHTTPClient, nil
	}

	client := &http.Client{Timeout: timeout}
	if f.testTransport != nil {
		client.Transport = f.testTransport
		return client, nil
	}

	ipStack := f.getIPStack(ctx)
	client.Transport = f.newPlainTransport(forced, ipStack)
	return client, nil
}

// NewMediaHTTPClient 给媒体（视频/图片）下发用：长连接复用 + 只限「等首字节」。
//
// 为什么不能直接用 NewHTTPClient：
//  1. 它给的是 &http.Client{Timeout: timeout}，Timeout 是**整请求**超时（含读 body）。
//     视频是 206 + Content-Length 的大响应，body 传到一半被这个超时掐断，客户端只会
//     收到残缺文件（curl 直接 exit=18）。这里改成不设 Client.Timeout，body 阶段靠
//     请求自带的 ctx 取消（客户端断开就停）。
//  2. 它的 transport 是 newOneShotTransport（DisableKeepAlives: true），每个分片都要
//     重新 TCP+TLS 握手（63MB 视频十几个分片 = 十几次握手）。这里换成 keep-alive 的
//     长连接 transport，并按「代理URL + IP 栈」缓存复用 —— 改完设置换代理会自然换 key。
//
// headerTimeout 只约束「响应头何时到」，超出说明上游连首字节都迟迟不给，才值得报错。
func (f *ClientFactory) NewMediaHTTPClient(ctx context.Context, headerTimeout time.Duration) *http.Client {
	// For testing: return the injected client
	if f.testHTTPClient != nil {
		return f.testHTTPClient
	}

	client := &http.Client{} // 刻意不设 Timeout：body 生命周期交给请求 ctx
	if f.testTransport != nil {
		client.Transport = f.testTransport
		return client
	}

	// 媒体请求同样走全局智能档：直接用裸 GetProxyURL() 会把 smart: 丢掉，
	// 结果视频分片全从代理节点下载（NAS 上播放缓冲慢就是这个）。
	// 有域名路由时按目标域名逐请求解析（媒体接口没有 feedID，规则/全局兜底），
	// transport 仍走 mediaTransport 的长连接缓存（按代理 URL 分桶）。
	ipStack := f.getIPStack(ctx)
	if provider, ok := f.routeProvider(); ok {
		client.Transport = f.newRouteTransport(provider, 0, true, headerTimeout, ipStack)
		return client
	}
	proxyURL := f.proxyProvider.GetProxyURL(ctx)
	if gp, ok := f.sourceProxy.(GlobalProxyProvider); ok {
		if u, ok2 := gp.GlobalProxyURL(ctx); ok2 {
			proxyURL = u
		}
	}
	client.Transport = f.mediaTransport(proxyURL, ipStack, headerTimeout)
	return client
}

// mediaTransport 取（或建）媒体专用的长连接 transport，按 key 复用。
func (f *ClientFactory) mediaTransport(proxyURL, ipStack string, headerTimeout time.Duration) http.RoundTripper {
	// N6：key 里带上 headerTimeout —— 不同调用方的首字节超时可能不同，不能共用一条 transport
	// （否则后建的那个静默拿到别人设的 ResponseHeaderTimeout）。
	key := proxyURL + "\x00" + ipStack + "\x00" + headerTimeout.String()
	if cached, ok := f.mediaTransports.Load(key); ok {
		return cached.(http.RoundTripper)
	}
	actual, _ := f.mediaTransports.LoadOrStore(key, f.buildMediaTransport(proxyURL, ipStack, headerTimeout))
	return actual.(http.RoundTripper)
}

// buildMediaTransport 造媒体档 transport。
//
// 必修2：智能代理档（smart:）下 f.newTransport 返回的是 *SmartTransport，两条腿都是
// newOneShotTransport（DisableKeepAlives: true、无首字节超时）—— 之前 mediaTransport
// 只对 *http.Transport 打补丁，整块被跳过，于是 smart 档（用户实际用的档位）长连接和
// 首字节超时全都不生效，首字节挂死 40s。这里对 smart 档也重建两条「media 档」腿再包进
// SmartTransport，保证底层腿一定是长连接 + ResponseHeaderTimeout。
func (f *ClientFactory) buildMediaTransport(proxyURL, ipStack string, headerTimeout time.Duration) http.RoundTripper {
	if rest, ok := strings.CutPrefix(proxyURL, smartMarker); ok {
		var viaProxy http.RoundTripper
		if rest != "" {
			viaProxy = f.newMediaTransport(ipStack, rest, headerTimeout)
		}
		return NewSmartTransport(f.newMediaTransport(ipStack, "", headerTimeout), viaProxy, f.domainMemory)
	}
	return f.newMediaTransport(ipStack, proxyURL, headerTimeout)
}

// newMediaTransport 造一条「长连接 + 只限响应头超时」的 *http.Transport。
// proxyURL 为空 = 直连；支持 http(s) 与 socks 代理，语义对齐 newPlainTransport，
// 只是换成长连接、并把 Client.Timeout 换成 ResponseHeaderTimeout。
// 拨号函数在这里按「直连腿 / 代理腿」分开取（见 makeDialFunc / makeProxyDialFunc）：
// 代理腿连上的是代理主机，连接守卫据此放行；解析不出代理主机时退回直连腿。
func (f *ClientFactory) newMediaTransport(ipStack, proxyURL string, headerTimeout time.Duration) *http.Transport {
	t := &http.Transport{
		DialContext:           f.makeDialFunc(ipStack),
		DisableKeepAlives:     false,
		ForceAttemptHTTP2:     true,
		ResponseHeaderTimeout: headerTimeout,
		MaxIdleConns:          32,
		MaxIdleConnsPerHost:   8,
		IdleConnTimeout:       90 * time.Second,
	}
	if proxyURL == "" {
		return t
	}
	parsed, err := url.Parse(proxyURL)
	if err != nil {
		return t
	}
	if strings.HasPrefix(parsed.Scheme, "socks") {
		var auth *proxy.Auth
		if parsed.User != nil {
			auth = &proxy.Auth{User: parsed.User.Username()}
			if pwd, ok := parsed.User.Password(); ok {
				auth.Password = pwd
			}
		}
		dialer, derr := proxy.SOCKS5("tcp", parsed.Host, auth, &ipStackDialer{ipStack: ""})
		if derr != nil {
			return t
		}
		t.DialContext = guardDialContext(func(ctx context.Context, network, addr string) (net.Conn, error) {
			return dialer.Dial(network, addr)
		}, true)
		return t
	}
	t.Proxy = http.ProxyURL(parsed)
	if parsed.Host != "" {
		t.DialContext = f.makeProxyDialFunc(ipStack)
	}
	return t
}

// NewAzureSession creates an azuretls.Session with proxy configuration.
func (f *ClientFactory) NewAzureSession(ctx context.Context, timeout time.Duration) *azuretls.Session {
	session := azuretls.NewSession()
	session.Browser = azuretls.Chrome
	session.SetTimeout(timeout)
	session.ModifyConfig = useStandardCertificateVerification

	proxyURL := f.proxyProvider.GetProxyURL(ctx)
	usingProxy := false
	if rest, ok := strings.CutPrefix(proxyURL, smartMarker); ok {
		// 智能档：azuretls 会话建好时还不知道目标域（连接级只能绑一套代理）——
		// 保守不绑代理；真正按域挑路由 SmartTransport 那条链管（学习也只在那边发生）。
		_ = rest
	} else if proxyURL != "" {
		_ = session.SetProxy(proxyURL)
		usingProxy = true
	}
	// SSRF 守卫（安全审查 F2 P1-3 残留）：媒体代理 / Anubis 回退同样在代抓用户输入 URL。
	// 直连腿拨号前解析校验全部 IP 并复核实际远端；重定向逐跳复核。显式代理腿只做跳检，
	// 不能拦拨号（拨的是用户代理主机，本地代理会被误伤）。测试工厂跳过以放行本地 httptest。
	if f.testHTTPClient == nil && !f.ssrfGuardDisabledForTest {
		if !usingProxy {
			session.Dial = GuardedDialContext
		}
		session.MaxRedirects = 8
		session.CheckRedirect = func(req *azuretls.Request, via []*azuretls.Request) error {
			if len(via) >= 8 {
				return azuretls.ErrTooManyRedirects
			}
			return AzureCheckRedirect(req.Url)
		}
	}

	return session
}

func useStandardCertificateVerification(config *tls.Config) error {
	// azuretls caches automatically discovered certificate pins globally. Those
	// pins become stale when a CDN rotates certificates, while browsers normally
	// rely on the CA chain and hostname verification instead.
	config.InsecureSkipVerify = false
	config.VerifyPeerCertificate = nil
	return nil
}

// NewHTTPClientForFeed 按来源（订阅）建客户端：先用「订阅 → 文件夹父级链 → 全局」解析出的代理，
// 解析不出来就退回全局那份（老行为）。每次现读，无缓存。
func (f *ClientFactory) NewHTTPClientForFeed(ctx context.Context, feedID int64, timeout time.Duration) *http.Client {
	// For testing: return the injected client
	if f.testHTTPClient != nil {
		return f.testHTTPClient
	}

	client := &http.Client{Timeout: timeout}
	if f.testTransport != nil {
		client.Transport = f.testTransport
		return client
	}

	ipStack := f.getIPStack(ctx)
	if provider, ok := f.routeProvider(); ok {
		client.Transport = f.newRouteTransport(provider, feedID, false, 0, ipStack)
		return client
	}
	client.Transport = f.newTransport(f.proxyURLForFeed(ctx, feedID), ipStack)
	return client
}

// NewHTTPClientGlobal 与订阅无关的全局调用（如插件站点登录动作）用的客户端：
// 全局是智能档时保留 smart: 前缀（先直连不通再代理 + 按域记忆），否则等价于普通全局代理。
// 为什么不能用 NewHTTPClientForFeed(ctx, 0)：那条路径直接取 GetProxyURL()（裸 URL），
// 会把「智能」退化成「强制代理」—— 登录/换 Cookie 就从代理节点出去（用户曾报登录 IP 落在海外节点）。
func (f *ClientFactory) NewHTTPClientGlobal(ctx context.Context, timeout time.Duration) *http.Client {
	if f.testHTTPClient != nil {
		return f.testHTTPClient
	}
	client := &http.Client{Timeout: timeout}
	if f.testTransport != nil {
		client.Transport = f.testTransport
		return client
	}
	ipStack := f.getIPStack(ctx)
	if provider, ok := f.routeProvider(); ok {
		client.Transport = f.newRouteTransport(provider, 0, false, 0, ipStack)
		return client
	}
	proxyURL := f.proxyProvider.GetProxyURL(ctx)
	if gp, ok := f.sourceProxy.(GlobalProxyProvider); ok {
		if u, ok2 := gp.GlobalProxyURL(ctx); ok2 {
			proxyURL = u
		}
	}
	client.Transport = f.newTransport(proxyURL, ipStack)
	return client
}

// NewAzureSessionForFeed 按来源（订阅）建 azuretls 会话（正文抓取走这条）。
func (f *ClientFactory) NewAzureSessionForFeed(ctx context.Context, feedID int64, timeout time.Duration) *azuretls.Session {
	session := azuretls.NewSession()
	session.Browser = azuretls.Chrome
	session.SetTimeout(timeout)
	session.ModifyConfig = useStandardCertificateVerification

	if proxyURL := f.proxyURLForFeed(ctx, feedID); proxyURL != "" {
		if _, ok := strings.CutPrefix(proxyURL, smartMarker); ok {
			// 智能档（按来源）：azuretls 会话层做不到按域换腿 —— 保守直连；
			// 正文抓取的按域路由与学习由 RSS 抓取链路的 SmartTransport 负责。
		} else {
			_ = session.SetProxy(proxyURL)
		}
	}

	return session
}

// NewAzureSessionForURL 按目标 URL 建 azuretls 会话：先按域名规则/来源/全局解析，
// 智能档再结合域记忆与一次短直连探测决定走直连还是代理。
//
// azuretls 只能在会话级绑一套代理（连接级没法按域换腿），所以必须在建会话时就把
// 目标域名交给解析层，而不是像 NewAzureSessionForFeed 那样拿到 smart: 就保守直连。
// 正文全文抓取（readability）与 Anubis 验证都走这条，否则域名规则对它们不生效。
func (f *ClientFactory) NewAzureSessionForURL(ctx context.Context, rawURL string, feedID int64, timeout time.Duration) *azuretls.Session {
	session := azuretls.NewSession()
	session.Browser = azuretls.Chrome
	session.SetTimeout(timeout)
	session.ModifyConfig = useStandardCertificateVerification

	proxyURL := f.azureProxyForURL(ctx, rawURL, feedID)
	if proxyURL != "" {
		_ = session.SetProxy(proxyURL)
	}
	// SSRF 守卫（安全审查 P1-2）：readability / original-site 不走 net/http 的拨号层，
	// 在这里把直连腿换成带私网判定的拨号，重定向逐跳复核目标主机。
	// 测试工厂（testHTTPClient != nil）要打本地 httptest 服务，跳过守卫。
	if f.testHTTPClient == nil && !f.ssrfGuardDisabledForTest {
		if proxyURL == "" {
			session.Dial = GuardedDialContext
		}
		session.MaxRedirects = 8
		session.CheckRedirect = func(req *azuretls.Request, via []*azuretls.Request) error {
			if len(via) >= 8 {
				return azuretls.ErrTooManyRedirects
			}
			return AzureCheckRedirect(req.Url)
		}
	}

	return session
}

// GuardURL 对即将由宿主代抓的 URL 做 SSRF 主机校验（测试工厂跳过，本地 httptest 需要）。
func (f *ClientFactory) GuardURL(ctx context.Context, rawURL string) error {
	if f == nil || f.testHTTPClient != nil || f.ssrfGuardDisabledForTest {
		return nil
	}
	return CheckURLHost(ctx, rawURL)
}

// azureProxyForURL 把一个目标 URL 的代理解析成具体 URL（空串 = 直连）。
// 域名规则 / 订阅链 / 全局统一交给 ProxyURLForHost；智能档再落到一条具体的腿。
func (f *ClientFactory) azureProxyForURL(ctx context.Context, rawURL string, feedID int64) string {
	parsed, err := url.Parse(rawURL)
	if err != nil || parsed.Hostname() == "" {
		// 目标都不合法，没法按域探测；智能档保守直连，别把 "smart:" 原样丢给 azuretls
		// （azuretls 只认 "://"，会把 smart:http://... 当坏 scheme 吞掉错误后静默直连）。
		if _, isSmart := strings.CutPrefix(f.proxyURLForFeed(ctx, feedID), smartMarker); isSmart {
			return ""
		}
		return f.proxyURLForFeed(ctx, feedID)
	}

	proxyURL := f.proxyURLForFeed(ctx, feedID)
	if provider, ok := f.routeProvider(); ok {
		if resolved, resolvedOK := provider.ProxyURLForHost(ctx, parsed.Hostname(), feedID); resolvedOK {
			proxyURL = resolved
		}
	}

	rest, isSmart := strings.CutPrefix(proxyURL, smartMarker)
	if !isSmart {
		return proxyURL
	}
	if rest == "" {
		return ""
	}
	host := parsed.Hostname()
	if f.domainMemory != nil {
		if mode, ok := f.domainMemory.MemoryModeFor(ctx, host); ok {
			if mode == "proxy" {
				return rest
			}
			return ""
		}
	}
	if f.directReachable(ctx, parsed) {
		return ""
	}
	return rest
}

// directReachable 做一次很短的直连探测（只验证 TCP 能连上）。
// 智能档没有域记忆时用它决定首包走哪条腿，避免正文抓取先白等一次完整超时。
func (f *ClientFactory) directReachable(ctx context.Context, target *url.URL) bool {
	host := target.Hostname()
	if host == "" {
		return false
	}
	port := target.Port()
	if port == "" {
		if target.Scheme == "https" {
			port = "443"
		} else {
			port = "80"
		}
	}
	probeCtx, cancel := context.WithTimeout(ctx, 1500*time.Millisecond)
	defer cancel()
	conn, err := f.makeDialFunc(f.getIPStack(ctx))(probeCtx, "tcp", net.JoinHostPort(host, port))
	if err != nil {
		return false
	}
	_ = conn.Close()
	return true
}

// routeProvider 若按来源解析器同时实现了域名路由（ProxySourceService 就是），返回它。
func (f *ClientFactory) routeProvider() (RouteProvider, bool) {
	if provider, ok := f.sourceProxy.(RouteProvider); ok && provider != nil {
		return provider, true
	}
	return nil, false
}

// proxyURLForFeed 按来源解析代理 URL；没有解析器 / 解析不出来 / feedID 非法 → 退回全局那份。
func (f *ClientFactory) proxyURLForFeed(ctx context.Context, feedID int64) string {
	if f.sourceProxy != nil && feedID > 0 {
		if proxyURL, ok := f.sourceProxy.ProxyURLForFeed(ctx, feedID); ok {
			// 解析成功时以解析结果为准：空串就是「这一条直连」，不能再回落到全局
			return proxyURL
		}
	}
	return f.proxyProvider.GetProxyURL(ctx)
}

// GetProxyURL returns the current proxy URL.
func (f *ClientFactory) GetProxyURL(ctx context.Context) string {
	return f.proxyProvider.GetProxyURL(ctx)
}

// TestProxy tests if the proxy is working by making a request to the given URL.
func (f *ClientFactory) TestProxy(ctx context.Context, testURL string) error {
	// 测试连通性不套域名规则：用户点「测试」就是要测这一套代理本身，不是测某条规则。
	client := &http.Client{Timeout: 10 * time.Second}
	if f.testHTTPClient != nil {
		client = f.testHTTPClient
	} else if f.testTransport != nil {
		client.Transport = f.testTransport
	} else {
		client.Transport = f.newTransport(f.proxyProvider.GetProxyURL(ctx), f.getIPStack(ctx))
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, testURL, nil)
	if err != nil {
		return err
	}

	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()

	return nil
}

// NewHTTPTransport creates an http.Transport with proxy configuration.
// This is useful when you need to customize the http.Client (e.g., CheckRedirect).
func (f *ClientFactory) NewHTTPTransport(ctx context.Context) http.RoundTripper {
	proxyURL := f.proxyProvider.GetProxyURL(ctx)
	ipStack := f.getIPStack(ctx)
	return f.newTransport(proxyURL, ipStack)
}

// TestProxyWithConfig tests a proxy configuration without saving it.
func (f *ClientFactory) TestProxyWithConfig(ctx context.Context, proxyURL, testURL string) error {
	ipStack := f.getIPStack(ctx)
	client := &http.Client{Timeout: 10 * time.Second}
	client.Transport = f.newTransport(proxyURL, ipStack)

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, testURL, nil)
	if err != nil {
		return err
	}

	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()

	return nil
}

// getIPStack returns the IP stack preference, defaulting to "default".
func (f *ClientFactory) getIPStack(ctx context.Context) string {
	if f.ipStackProvider == nil {
		return "default"
	}
	return f.ipStackProvider.GetIPStack(ctx)
}

// newTransport creates an http.Transport with proxy and IP stack configuration.
// 50 批 2.2：proxyURL 形如 "smart:<url>" 时走智能传输（先直连短探测 → 代理，按域记忆）。
func (f *ClientFactory) newTransport(proxyURL, ipStack string) http.RoundTripper {
	dialFunc := f.makeDialFunc(ipStack)

	if rest, ok := strings.CutPrefix(proxyURL, smartMarker); ok {
		// ":"后为空 = 没配代理：智能退化为「直连 + 学习」
		var viaProxy http.RoundTripper
		if rest != "" {
			viaProxy = f.newPlainTransport(rest, ipStack)
		}
		return NewSmartTransport(newOneShotTransport(dialFunc, nil), viaProxy, f.domainMemory)
	}

	return f.newPlainTransport(proxyURL, ipStack)
}

// newPlainTransport 老的传输构造（直连或指定代理）。
func (f *ClientFactory) newPlainTransport(proxyURL, ipStack string) http.RoundTripper {
	dialFunc := f.makeDialFunc(ipStack)

	if proxyURL == "" {
		return newOneShotTransport(dialFunc, nil)
	}

	parsed, err := url.Parse(proxyURL)
	if err != nil {
		return newOneShotTransport(dialFunc, nil)
	}

	// Check if it's a SOCKS proxy
	if strings.HasPrefix(parsed.Scheme, "socks") {
		// Extract auth if present
		var auth *proxy.Auth
		if parsed.User != nil {
			auth = &proxy.Auth{
				User: parsed.User.Username(),
			}
			if password, ok := parsed.User.Password(); ok {
				auth.Password = password
			}
		}

		// Create SOCKS5 dialer with custom dial function
		dialer, err := proxy.SOCKS5("tcp", parsed.Host, auth, &ipStackDialer{ipStack: ipStack})
		if err != nil {
			return newOneShotTransport(dialFunc, nil)
		}

		// Create transport with SOCKS5 dialer
		return newOneShotTransport(guardDialContext(func(ctx context.Context, network, addr string) (net.Conn, error) {
			return dialer.Dial(network, addr)
		}, true), nil)
	}

	// For HTTP/HTTPS proxies, use standard http.ProxyURL with custom dial
	// 拨的是代理主机：换成「代理腿」拨号函数，连接守卫据此放行代理主机（parsed.Host 为空
	// 说明这不是一个真的代理地址，仍按直连腿复核）。
	if parsed.Host != "" {
		dialFunc = f.makeProxyDialFunc(ipStack)
	}
	return newOneShotTransport(dialFunc, http.ProxyURL(parsed))
}

func newOneShotTransport(dialContext func(ctx context.Context, network, addr string) (net.Conn, error), proxy func(*http.Request) (*url.URL, error)) *http.Transport {
	return &http.Transport{
		Proxy:             proxy,
		DialContext:       dialContext,
		DisableKeepAlives: true,
	}
}

// ipStackDialer implements proxy.Dialer for SOCKS5 with IP stack preference.
type ipStackDialer struct {
	ipStack string
}

func (d *ipStackDialer) Dial(network, addr string) (net.Conn, error) {
	return dialWithIPStack(context.Background(), network, addr, d.ipStack)
}

// makeDialFunc creates a DialContext function with IP stack preference（直连腿）。
// 建连成功后会跑一次 context 上的连接守卫（没挂守卫 = 老行为）。
func (f *ClientFactory) makeDialFunc(ipStack string) func(ctx context.Context, network, addr string) (net.Conn, error) {
	return guardDialContext(f.rawDialFunc(ipStack), false)
}

// makeProxyDialFunc 拨给代理主机的腿：建连成功后同样跑连接守卫，但 viaProxy=true。
func (f *ClientFactory) makeProxyDialFunc(ipStack string) func(ctx context.Context, network, addr string) (net.Conn, error) {
	return guardDialContext(f.rawDialFunc(ipStack), true)
}

// rawDialFunc 不带守卫的拨号函数（按 IP 栈偏好）；守卫由 guardDialContext 统一套上。
func (f *ClientFactory) rawDialFunc(ipStack string) func(ctx context.Context, network, addr string) (net.Conn, error) {
	return func(ctx context.Context, network, addr string) (net.Conn, error) {
		return dialWithIPStack(ctx, network, addr, ipStack)
	}
}

// dialWithIPStack dials with IP stack preference and fallback.
// - "default": uses Go's default Happy Eyeballs behavior
// - "ipv4": tries IPv4 first, falls back to IPv6 on timeout/failure
// - "ipv6": tries IPv6 first, falls back to IPv4 on timeout/failure
func dialWithIPStack(ctx context.Context, network, addr string, ipStack string) (net.Conn, error) {
	switch ipStack {
	case "ipv4":
		logger.Debug("dialing with IPv4 preference", "module", "network", "action", "dial", "resource", "network", "result", "ok", "addr", addr)
		return dialWithPreference(ctx, addr, "tcp4", "tcp6")
	case "ipv6":
		logger.Debug("dialing with IPv6 preference", "module", "network", "action", "dial", "resource", "network", "result", "ok", "addr", addr)
		return dialWithPreference(ctx, addr, "tcp6", "tcp4")
	default:
		// Happy Eyeballs - use standard Dialer
		logger.Debug("dialing with Happy Eyeballs", "module", "network", "action", "dial", "resource", "network", "result", "ok", "addr", addr)
		d := &net.Dialer{Timeout: 30 * time.Second}
		return d.DialContext(ctx, network, addr)
	}
}

// dialWithPreference tries the primary network first, then falls back to secondary.
func dialWithPreference(ctx context.Context, addr, primary, fallback string) (net.Conn, error) {
	// Try primary with 3 second timeout
	d := &net.Dialer{Timeout: 3 * time.Second}
	conn, err := d.DialContext(ctx, primary, addr)
	if err == nil {
		logger.Debug("dial succeeded", "module", "network", "action", "dial", "resource", "network", "result", "ok", "network", primary, "addr", addr)
		return conn, nil
	}

	// Primary failed, try fallback with longer timeout
	logger.Debug("primary dial failed, trying fallback", "module", "network", "action", "dial", "resource", "network", "result", "skipped", "primary", primary, "fallback", fallback, "addr", addr, "error", err)
	d.Timeout = 30 * time.Second
	conn, err = d.DialContext(ctx, fallback, addr)
	if err == nil {
		logger.Debug("fallback dial succeeded", "module", "network", "action", "dial", "resource", "network", "result", "ok", "network", fallback, "addr", addr)
	} else {
		logger.Debug("fallback dial failed", "module", "network", "action", "dial", "resource", "network", "result", "failed", "network", fallback, "addr", addr, "error", err)
	}
	return conn, err
}

// ExtractHost returns the host from a URL string.
func ExtractHost(rawURL string) string {
	u, err := url.Parse(rawURL)
	if err != nil {
		return ""
	}
	return u.Host
}
