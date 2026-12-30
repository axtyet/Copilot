package service

import (
	"net"
	"net/url"
	"strings"

	"golang.org/x/net/publicsuffix"
)

// credentialSiteHostAliases 把历史上按品牌命名的站点键和真实主机名归一为同一个站点身份。
// 新插件只声明 network.hosts / credentialSiteFrom，不再手写站点别名；这里只负责兼容老数据与
// 收藏（bilibili / zhihu / x）已有账号键。
var credentialSiteHostAliases = map[string]string{
	"bilibili.com": "bilibili",
	"b23.tv":       "bilibili",
	"zhihu.com":    "zhihu",
	"x.com":        "x",
	"twitter.com":  "x",
}

// defaultPort 给定 URL scheme 的默认端口；URL 推导站点键时默认端口省略，非默认端口保留。
func defaultPort(scheme string) string {
	switch strings.ToLower(scheme) {
	case "https":
		return "443"
	case "http":
		return "80"
	}
	return ""
}

// credentialSiteFromURL 从自托管插件填写的 URL 推导站点键：host[:非默认端口]。
//
// 与网络声明主机不同，自托管实例必须保留子域名与端口：reader.example.org 与
// example.org:8080 是两个独立实例，不能折叠成同一个注册域。127.0.0.1:8080 本身就是合法站点键。
func credentialSiteFromURL(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	if !strings.Contains(raw, "://") {
		raw = "http://" + raw
	}
	u, err := url.Parse(raw)
	if err != nil || strings.TrimSpace(u.Host) == "" {
		return ""
	}
	host := strings.ToLower(strings.TrimSuffix(u.Hostname(), "."))
	if host == "" {
		return ""
	}
	if port := u.Port(); port != "" && port != defaultPort(u.Scheme) {
		if alias, ok := credentialSiteAliasForHost(host); ok {
			return net.JoinHostPort(alias, port)
		}
		return net.JoinHostPort(host, port)
	}
	if alias, ok := credentialSiteAliasForHost(host); ok {
		return alias
	}
	return host
}

// canonicalCredentialSite 归一已确定的站点键：
//   - URL → host[:非默认端口]；
//   - 已知品牌主机（bilibili.com/b23.tv/zhihu.com/x.com/twitter.com，含子域名）→ 历史站点键；
//   - 其余主机/站点键只做小写、去端口默认值与路径，不再折叠到注册域。
//
// 注册域折叠只发生在 manifest network.hosts 推导阶段（credentialSiteFromHostPattern）；
// 自托管 URL 推导出的 reader.example.org / 127.0.0.1:8080 必须原样保留，才能区分同一
// 注册域下的不同实例，并保证写入、读取、凭证库展示使用同一个站点键。
func canonicalCredentialSite(raw string) string {
	raw = strings.TrimSpace(strings.ToLower(raw))
	if raw == "" {
		return ""
	}
	if strings.Contains(raw, "://") {
		return credentialSiteFromURL(raw)
	}
	if i := strings.Index(raw, "/"); i >= 0 {
		raw = strings.TrimSpace(raw[:i])
	}
	raw = strings.TrimSuffix(raw, ".")
	if raw == "" {
		return ""
	}
	host := raw
	port := ""
	if h, p, err := net.SplitHostPort(raw); err == nil {
		host, port = h, p
	} else if strings.HasPrefix(raw, "[") && strings.HasSuffix(raw, "]") {
		host = strings.TrimSuffix(strings.TrimPrefix(raw, "["), "]")
	}
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	if host == "" {
		return ""
	}
	if alias, ok := credentialSiteAliasForHost(host); ok {
		if port != "" {
			return net.JoinHostPort(alias, port)
		}
		return alias
	}
	if port != "" {
		return net.JoinHostPort(host, port)
	}
	return host
}

// credentialSiteFromHostPattern 把 manifest network.hosts 的一项（可能是 *.example.com / 主机名 / 主机:端口）
// 归一成站点键；通配符 "*" 表示不限主机，不产生具体站点。
func credentialSiteFromHostPattern(raw string) string {
	raw = strings.TrimSpace(strings.ToLower(raw))
	if raw == "" || raw == "*" {
		return ""
	}
	raw = strings.TrimPrefix(raw, "*.")
	// 通配主机只取主机部分；端口仍可保留（仅当显式给了端口）。
	hostPart := raw
	port := ""
	if h, p, err := net.SplitHostPort(raw); err == nil {
		hostPart, port = h, p
	} else if i := strings.Index(raw, "/"); i >= 0 {
		hostPart = raw[:i]
	}
	hostPart = strings.TrimSuffix(strings.TrimPrefix(hostPart, "."), ".")
	if hostPart == "" {
		return ""
	}
	if alias, ok := credentialSiteAliasForHost(hostPart); ok {
		return alias
	}
	if isIPHost(hostPart) || hostPart == "localhost" || !strings.Contains(hostPart, ".") {
		if port != "" {
			return net.JoinHostPort(hostPart, port)
		}
		return hostPart
	}
	registrable := hostPart
	if base, err := publicsuffix.EffectiveTLDPlusOne(hostPart); err == nil && base != "" {
		registrable = base
	}
	if alias, ok := credentialSiteHostAliases[registrable]; ok {
		return alias
	}
	if port != "" {
		return net.JoinHostPort(registrable, port)
	}
	return registrable
}

// credentialSiteAliasForHost 主机名命中历史品牌别名（含任意子域名）时返回对应站点键。
func credentialSiteAliasForHost(host string) (string, bool) {
	host = strings.TrimSuffix(strings.ToLower(strings.TrimSpace(host)), ".")
	for aliasHost, site := range credentialSiteHostAliases {
		if host == aliasHost || strings.HasSuffix(host, "."+aliasHost) {
			return site, true
		}
	}
	return "", false
}

func isIPHost(host string) bool {
	host = strings.Trim(host, "[]")
	return net.ParseIP(host) != nil
}
