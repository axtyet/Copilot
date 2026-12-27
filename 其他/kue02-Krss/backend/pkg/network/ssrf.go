package network

import (
	"context"
	"fmt"
	"net"
	"net/url"
	"strings"
	"time"
)

// ErrSSRFBlocked 出网目标落在回环 / 私网 / 链路本地 / 保留网段时返回的错误。
var ErrSSRFBlocked = fmt.Errorf("outbound target is in a blocked address range")

// ssrfReservedNets 标准库 IsPrivate/IsLoopback 没覆盖、但同样不该由宿主代抓的保留网段：
// CGNAT、IETF 协议保留、基准测试、广播保留、文档示例段（RFC 5737）、IPv6 站点本地（fec0::/10）
// 与文档段（2001:db8::/32）。
var ssrfReservedNets = func() []*net.IPNet {
	out := make([]*net.IPNet, 0, 12)
	for _, cidr := range []string{
		"0.0.0.0/8", "100.64.0.0/10", "192.0.0.0/24", "198.18.0.0/15", "240.0.0.0/4",
		"192.0.2.0/24", "198.51.100.0/24", "203.0.113.0/24",
		"2001:db8::/32", "fec0::/10",
	} {
		if _, n, err := net.ParseCIDR(cidr); err == nil && n != nil {
			out = append(out, n)
		}
	}
	return out
}()

// IsBlockedIP SSRF 判定：loopback / private（含 ULA）/ link-local / unspecified / multicast /
// 保留段全部拒。IPv4-mapped IPv6 先归一到 IPv4 再判。
func IsBlockedIP(ip net.IP) bool {
	if ip == nil {
		return true
	}
	if v4 := ip.To4(); v4 != nil {
		ip = v4
	}
	if ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() ||
		ip.IsUnspecified() || ip.IsMulticast() {
		return true
	}
	for _, n := range ssrfReservedNets {
		if n.Contains(ip) {
			return true
		}
	}
	return false
}

// CheckHostIPs 对 hostname 做宿主本地解析（字面 IP 直接判定），全部解析结果必须都是公网地址；
// 只要有一条命中 blocked 段就整次拒绝（fail-closed，避免多 A 记录混入内网），解析失败同样拒绝。
func CheckHostIPs(ctx context.Context, host string) error {
	host = strings.TrimSpace(strings.TrimSuffix(strings.TrimPrefix(host, "["), "]"))
	if host == "" {
		return fmt.Errorf("%w: empty host", ErrSSRFBlocked)
	}
	if ip := net.ParseIP(host); ip != nil {
		if IsBlockedIP(ip) {
			return fmt.Errorf("%w: %s", ErrSSRFBlocked, ip.String())
		}
		return nil
	}
	lookupCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	addrs, err := net.DefaultResolver.LookupIPAddr(lookupCtx, host)
	if err != nil {
		return fmt.Errorf("%w: resolve %s: %v", ErrSSRFBlocked, host, err)
	}
	if len(addrs) == 0 {
		return fmt.Errorf("%w: %s has no address", ErrSSRFBlocked, host)
	}
	for _, a := range addrs {
		if IsBlockedIP(a.IP) {
			return fmt.Errorf("%w: %s -> %s", ErrSSRFBlocked, host, a.IP.String())
		}
	}
	return nil
}

// CheckURLHost 校验一个 http/https URL 的主机是否指向公网（scheme / host 非法或解析失败均拒）。
func CheckURLHost(ctx context.Context, rawURL string) error {
	u, err := url.Parse(rawURL)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" {
		return fmt.Errorf("%w: invalid url", ErrSSRFBlocked)
	}
	return CheckHostIPs(ctx, u.Hostname())
}

// GuardedDialContext 带 SSRF 守卫的拨号：先解析并校验全部地址，再直连已校验的 IP（防止
// DNS rebinding 在「校验」和「建连」之间换成内网），建连后再复核实际远端地址。
// 用作 azuretls Session.Dial，覆盖 readability / 原文抓取等不走 net/http 的出网路径。
func GuardedDialContext(ctx context.Context, network, addr string) (net.Conn, error) {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return nil, fmt.Errorf("%w: invalid addr %q", ErrSSRFBlocked, addr)
	}
	host = strings.Trim(host, "[]")
	var ips []net.IP
	if ip := net.ParseIP(host); ip != nil {
		if IsBlockedIP(ip) {
			return nil, fmt.Errorf("%w: %s", ErrSSRFBlocked, ip.String())
		}
		ips = []net.IP{ip}
	} else {
		lookupCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
		addrs, lookupErr := net.DefaultResolver.LookupIPAddr(lookupCtx, host)
		cancel()
		if lookupErr != nil {
			return nil, fmt.Errorf("%w: resolve %s: %v", ErrSSRFBlocked, host, lookupErr)
		}
		if len(addrs) == 0 {
			return nil, fmt.Errorf("%w: %s has no address", ErrSSRFBlocked, host)
		}
		for _, a := range addrs {
			if IsBlockedIP(a.IP) {
				return nil, fmt.Errorf("%w: %s -> %s", ErrSSRFBlocked, host, a.IP.String())
			}
			ips = append(ips, a.IP)
		}
	}
	dialer := &net.Dialer{Timeout: 15 * time.Second, KeepAlive: 30 * time.Second}
	var lastErr error
	for _, ip := range ips {
		conn, dialErr := dialer.DialContext(ctx, network, net.JoinHostPort(ip.String(), port))
		if dialErr != nil {
			lastErr = dialErr
			continue
		}
		if remote, ok := conn.RemoteAddr().(*net.TCPAddr); ok && remote != nil && IsBlockedIP(remote.IP) {
			_ = conn.Close()
			return nil, fmt.Errorf("%w: dial-time address %s", ErrSSRFBlocked, remote.IP.String())
		}
		return conn, nil
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("no address to dial")
	}
	return nil, lastErr
}

// GuardAzureSession 给 azuretls 会话挂上 SSRF 守卫：直连腿换自定义拨号，所有腿都在重定向前
// 逐跳复核目标主机（返回 azuretls 会话需要的 CheckRedirect 回调）。
func AzureCheckRedirect(reqURL string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	return CheckURLHost(ctx, reqURL)
}
