// 插件请求 BaseURL 解析：把「本机回环访问」换算成插件可对外拼接的非回环地址。
//
// 背景：阅读器 API / 公开分享 / 动作调用透传给插件的 BaseURL 取自请求 origin。本机打开时
// origin 是 127.0.0.1 / localhost，插件拿它拼出来的链接在局域网 / 远端不可达。这里按
// 「远程访问隧道端点 → 本机局域网 IP → 原 origin」的优先级解析；非回环 origin 原样返回，
// 不做无谓替换。

package handler

import (
	"context"
	"net"
	"net/url"
	"strings"
	"time"

	"github.com/labstack/echo/v4"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

var (
	// remoteAccessCacheTTL 远程访问清单缓存 TTL：避免每个 reader API 请求都去 RPC 插件。
	remoteAccessCacheTTL = 20 * time.Second
	// remoteAccessResolveTimeout 单次远程访问清单查询超时：插件不可达时快速降级，不拖住公开/API 路由。
	remoteAccessResolveTimeout = 1500 * time.Millisecond
	// lanIPCacheTTL 本机局域网 IP 探测结果缓存 TTL：避免高频回环请求反复拨号/枚举网卡。
	lanIPCacheTTL = 30 * time.Second
)

// remoteAccessSnapshot 读远程访问清单（带短缓存 + 并发保护）。查询失败 / 插件不可达静默降级为空清单，
// 不返回错误给主请求；空清单同样缓存一个 TTL，避免隧道进程没起时被反复 RPC 打爆。
func (h *PluginHandler) remoteAccessSnapshot(ctx context.Context) service.RemoteAccessListResult {
	if snapshot, ok := h.cachedRemoteAccessSnapshot(); ok {
		return snapshot
	}
	// 单飞：TTL 过期瞬间的并发回环请求只让一个去查插件，其余等它刷新后复用缓存。
	h.remoteAccessFetchMu.Lock()
	defer h.remoteAccessFetchMu.Unlock()
	if snapshot, ok := h.cachedRemoteAccessSnapshot(); ok {
		return snapshot
	}

	lister := h.remoteAccessLister
	if lister == nil {
		type remoteAccessLister interface {
			RemoteAccessList(context.Context) (service.RemoteAccessListResult, error)
		}
		if impl, ok := h.service.(remoteAccessLister); ok {
			lister = impl.RemoteAccessList
		}
	}

	var snapshot service.RemoteAccessListResult
	if lister != nil {
		callCtx, cancel := context.WithTimeout(ctx, remoteAccessResolveTimeout)
		defer cancel()
		if result, err := lister(callCtx); err == nil {
			snapshot = result
		}
	}

	h.remoteAccessCacheMu.Lock()
	h.remoteAccessCache = snapshot
	h.remoteAccessCacheAt = time.Now()
	h.remoteAccessCacheMu.Unlock()
	return snapshot
}

func (h *PluginHandler) cachedRemoteAccessSnapshot() (service.RemoteAccessListResult, bool) {
	h.remoteAccessCacheMu.Lock()
	defer h.remoteAccessCacheMu.Unlock()
	if !h.remoteAccessCacheAt.IsZero() && time.Since(h.remoteAccessCacheAt) < remoteAccessCacheTTL {
		return h.remoteAccessCache, true
	}
	return service.RemoteAccessListResult{}, false
}

// remoteAccessBaseURL 从运行中的远程访问端点挑一个对外地址：先 public，再 tailnet；忽略 login 引导链接。
// 任何非法 URL / 凭证 / 路径都在这里被归一化剔除，进不了返回链接。
func remoteAccessBaseURL(snapshot service.RemoteAccessListResult) string {
	var tailnet string
	for _, item := range snapshot.Items {
		if item.State != plugin.RemoteAccessStateRunning {
			continue
		}
		for _, ep := range item.Endpoints {
			origin := normalizeOrigin(ep.URL)
			if origin == "" || isLoopbackOrigin(origin) {
				continue
			}
			switch ep.Kind {
			case plugin.RemoteAccessKindPublic:
				return origin
			case plugin.RemoteAccessKindTailnet:
				if tailnet == "" {
					tailnet = origin
				}
			}
		}
	}
	return tailnet
}

// baseURL 对外访问 origin（scheme://host[:port]，不带路径/尾斜杠/查询/凭证）。
// 非回环 origin 保持原样；回环 origin 按「隧道端点 → 局域网 IP → 原 origin」降级。
func (h *PluginHandler) baseURL(c echo.Context) string {
	origin := originFromRequest(c)
	if origin == "" {
		return ""
	}
	if !isLoopbackOrigin(origin) {
		return origin
	}

	if remote := remoteAccessBaseURL(h.remoteAccessSnapshot(c.Request().Context())); remote != "" {
		return remote
	}
	if lan := h.lanOrigin(c, origin); lan != "" {
		return lan
	}
	return origin
}

// lanOrigin 取本机局域网 IP 并带上请求端口；探测不到返回空串，由上层回落原 origin。
func (h *PluginHandler) lanOrigin(c echo.Context, origin string) string {
	ip := h.cachedLANIP()
	if ip == "" {
		return ""
	}
	parsed, err := url.Parse(origin)
	if err != nil {
		return ""
	}
	ip = strings.Trim(ip, "[]")
	host := ip
	if strings.Contains(ip, ":") {
		host = "[" + ip + "]"
	}
	if port := parsed.Port(); port != "" {
		host = net.JoinHostPort(ip, port)
	}
	return parsed.Scheme + "://" + host
}

// cachedLANIP 缓存局域网 IP 探测结果（短 TTL），避免每个回环请求都拨号/枚举网卡。
func (h *PluginHandler) cachedLANIP() string {
	h.lanIPCacheMu.Lock()
	defer h.lanIPCacheMu.Unlock()
	if !h.lanIPCacheAt.IsZero() && time.Since(h.lanIPCacheAt) < lanIPCacheTTL {
		return h.lanIPCacheValue
	}
	ipResolver := h.lanIPResolver
	if ipResolver == nil {
		ipResolver = detectLANIP
	}
	ip := strings.TrimSpace(ipResolver())
	if ip != "" && !usableLANIP(ip) {
		ip = ""
	}
	h.lanIPCacheValue = ip
	h.lanIPCacheAt = time.Now()
	return ip
}

// isLoopbackOrigin 判断 origin 主机是否为回环地址：localhost / 127.0.0.0/8 / ::1。
func isLoopbackOrigin(origin string) bool {
	parsed, err := url.Parse(origin)
	if err != nil {
		return false
	}
	return isLoopbackHost(parsed.Hostname())
}

func isLoopbackHost(host string) bool {
	host = strings.TrimSuffix(strings.TrimPrefix(strings.TrimSpace(host), "["), "]")
	if i := strings.IndexByte(host, '%'); i >= 0 {
		host = host[:i]
	}
	host = strings.TrimSuffix(host, ".")
	if strings.EqualFold(host, "localhost") || strings.HasSuffix(strings.ToLower(host), ".localhost") {
		return true
	}
	ip := net.ParseIP(host)
	if ip == nil {
		return false
	}
	return ip.IsLoopback() || ip.IsUnspecified()
}

// normalizeOrigin 把插件上报的端点 URL 归一成 origin：只接受 http/https，去路径/查询/片段/凭证，
// 保留 host 与端口；任何异常形态返回空串。
func normalizeOrigin(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	u, err := url.Parse(raw)
	if err != nil {
		return ""
	}
	scheme := strings.ToLower(u.Scheme)
	if scheme != "http" && scheme != "https" {
		return ""
	}
	if u.Host == "" || u.Hostname() == "" || u.User != nil ||
		(u.Path != "" && u.Path != "/") || u.RawQuery != "" || u.Fragment != "" {
		return ""
	}
	if strings.ContainsAny(u.Host, " \t\r\n/\\?#@") {
		return ""
	}
	return scheme + "://" + u.Host
}

// detectLANIP 探测本机局域网可达 IP：先走默认路由出站地址（UDP 拨号不发包），再枚举网卡兜底。
// 排除回环 / 链路本地 / 未指定地址与明显虚拟网卡（veth / docker / bridge 等）；优先 IPv4。
func detectLANIP() string {
	var privateV4, otherV4, v6 string
	ifaces, err := net.Interfaces()
	if err == nil {
		for _, iface := range ifaces {
			if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
				continue
			}
			if isVirtualNIC(iface.Name) {
				continue
			}
			addrs, err := iface.Addrs()
			if err != nil {
				continue
			}
			for _, addr := range addrs {
				ip, _, err := net.ParseCIDR(addr.String())
				if err != nil || !usableLANIP(ip.String()) {
					continue
				}
				if v4 := ip.To4(); v4 != nil {
					if v4.IsPrivate() {
						if privateV4 == "" {
							privateV4 = v4.String()
						}
					} else if otherV4 == "" {
						otherV4 = v4.String()
					}
				} else if v6 == "" {
					v6 = ip.String()
				}
			}
		}
	}
	// 优先物理网卡上的私有 IPv4；没有时再看默认路由出站地址（UDP 拨号不发包），最后兜底其它地址。
	if privateV4 != "" {
		return privateV4
	}
	if ip := outboundLocalIP(); ip != "" && usableLANIP(ip) {
		return ip
	}
	if otherV4 != "" {
		return otherV4
	}
	return v6
}

func outboundLocalIP() string {
	conn, err := net.Dial("udp", "1.1.1.1:80")
	if err != nil {
		return ""
	}
	defer conn.Close()
	if addr, ok := conn.LocalAddr().(*net.UDPAddr); ok && addr != nil {
		return addr.IP.String()
	}
	return ""
}

func usableLANIP(raw string) bool {
	ip := net.ParseIP(strings.TrimSuffix(strings.TrimPrefix(strings.TrimSpace(raw), "["), "]"))
	if ip == nil || ip.IsLoopback() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() ||
		ip.IsUnspecified() || ip.IsMulticast() {
		return false
	}
	return true
}

// isVirtualNIC 按名字剔除明显的容器 / 虚拟机虚拟网卡；名字匹配不到时不做激进判断。
func isVirtualNIC(name string) bool {
	lower := strings.ToLower(name)
	for _, prefix := range []string{
		"veth", "docker", "br-", "bridge", "virbr", "vboxnet", "vmnet", "flannel", "cni",
		"utun", "tap", "tun", "tailscale", "zt", "awdl", "llw", "anpi",
		"vme", "pdvnet", "vnic",
	} {
		if strings.HasPrefix(lower, prefix) {
			return true
		}
	}
	return false
}
