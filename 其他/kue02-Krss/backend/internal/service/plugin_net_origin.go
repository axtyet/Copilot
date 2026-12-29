package service

import (
	"net"
	"net/url"
	"strings"
)

// pluginMetadataIPs 云厂商元数据服务地址。这些地址**永远**不在用户显式放行范围内：
// 即使插件页把它加进了用户主机，解析到这里仍按 SSRF 拦截（§2.5 受控私网信任模型）。
var pluginMetadataIPs = []net.IP{
	net.ParseIP("169.254.169.254"), // AWS / 多数云通用 IMDS
	net.ParseIP("169.254.170.2"),   // 阿里云 / 部分云 metadata
	net.ParseIP("fd00:ec2::254"),  // 部分云 IPv6 metadata
}

// isPluginMetadataIP 判断一个 IP 是否为云元数据地址（兼容 IPv4-mapped IPv6 表示）。
func isPluginMetadataIP(ip net.IP) bool {
	if ip == nil {
		return false
	}
	for _, meta := range pluginMetadataIPs {
		if ip.Equal(meta) {
			return true
		}
	}
	return false
}

// NormalizePluginNetOrigin 把用户录入的原始 origin 归一化为规范形式：scheme://host[:port]。
// 非法形态（非 http/https、带 userinfo、含通配符、带 path/query/fragment、主机为空）返回 ErrInvalid。
// 端口：http 默认 80、https 默认 443 省略；其余端口保留。主机名小写、去结尾点；IPv6 保留括号。
func NormalizePluginNetOrigin(raw string) (string, error) {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil {
		return "", ErrInvalid
	}
	if u.Scheme != "http" && u.Scheme != "https" {
		return "", ErrInvalid
	}
	if u.User != nil {
		// userinfo（user:pass@host）不属于 origin 一部分，禁止录入。
		return "", ErrInvalid
	}
	host := u.Hostname()
	if host == "" {
		return "", ErrInvalid
	}
	host = strings.ToLower(strings.TrimSuffix(strings.TrimSpace(host), "."))
	if host == "" || strings.ContainsAny(host, "*[]") {
		// 不允许通配符；IPv6 的方括号只在 u.Host 上保留，hostname 字段里不应出现，这里兜底拒掉。
		return "", ErrInvalid
	}
	if u.Path != "" && u.Path != "/" {
		return "", ErrInvalid
	}
	if u.RawQuery != "" || u.Fragment != "" {
		return "", ErrInvalid
	}
	port := u.Port()
	// 去掉协议默认端口，保证同一目标只存一份规范 origin。
	if (u.Scheme == "http" && port == "80") || (u.Scheme == "https" && port == "443") {
		port = ""
	}
	// IPv6 主机在规范 origin 里必须带括号：用 u.Host 的括号形态，替换成归一化后的主机名。
	hostField := u.Host
	if strings.HasPrefix(hostField, "[") {
		hostField = "[" + host + "]"
		if port != "" {
			hostField += ":" + port
		}
	} else {
		hostField = host
		if port != "" {
			hostField += ":" + port
		}
	}
	return u.Scheme + "://" + hostField, nil
}

// pluginNetOriginOf 从已解析的请求 URL 取规范 origin（scheme://host[:port]）。
// 与 NormalizePluginNetOrigin 同口径，但不再做 path/query 拦截（请求 URL 已在前面校验过）。
func pluginNetOriginOf(u *url.URL) string {
	host := strings.ToLower(strings.TrimSuffix(u.Hostname(), "."))
	port := u.Port()
	if (u.Scheme == "http" && port == "80") || (u.Scheme == "https" && port == "443") {
		port = ""
	}
	var hostField string
	if strings.HasPrefix(u.Host, "[") {
		hostField = "[" + host + "]"
	} else {
		hostField = host
	}
	if port != "" {
		hostField += ":" + port
	}
	return u.Scheme + "://" + hostField
}

// pluginNetOriginExactMatch 精确 origin 匹配（用户显式放行主机口径）：两边都按规范 origin 比。
func pluginNetOriginExactMatch(origin string, userHosts []string) bool {
	if origin == "" {
		return false
	}
	for _, h := range userHosts {
		if h == origin {
			return true
		}
	}
	return false
}
