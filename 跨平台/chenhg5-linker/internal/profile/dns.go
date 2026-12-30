package profile

import (
	"encoding/json"
	"fmt"
	"net/netip"
	"net/url"
	"regexp"
	"slices"
	"strings"

	"gopkg.in/yaml.v3"
)

// HostValue is what a hosts entry maps a name to: one or more IP
// addresses, or one other domain name (an alias). In YAML it is a single
// string or a list.
type HostValue []string

// UnmarshalYAML accepts a string or a list of strings.
func (h *HostValue) UnmarshalYAML(n *yaml.Node) error {
	if n.Kind == yaml.ScalarNode {
		*h = HostValue{n.Value}
		return nil
	}
	var list []string
	if err := n.Decode(&list); err != nil {
		return err
	}
	*h = list
	return nil
}

// MarshalYAML writes a single value as a plain string.
func (h HostValue) MarshalYAML() (any, error) {
	if len(h) == 1 {
		return h[0], nil
	}
	return []string(h), nil
}

// UnmarshalJSON accepts a string or a list of strings.
func (h *HostValue) UnmarshalJSON(b []byte) error {
	var s string
	if err := json.Unmarshal(b, &s); err == nil {
		*h = HostValue{s}
		return nil
	}
	var list []string
	if err := json.Unmarshal(b, &list); err != nil {
		return fmt.Errorf("hosts value: want a string or a list of strings")
	}
	*h = list
	return nil
}

// MarshalJSON writes a list, so clients see one shape.
func (h HostValue) MarshalJSON() ([]byte, error) {
	return json.Marshal([]string(h))
}

// DNSPolicy sends queries for some names to a chosen DNS server, like
// Clash's nameserver-policy or Surge's server: option.
type DNSPolicy struct {
	// Match is a domain suffix ("corp.example.com" matches it and its
	// subdomains), "RULE-SET:<name>" (a rule_sets entry),
	// "GEOSITE:<category>" or "WILDCARD:<pattern>" (mihomo's wildcards:
	// each "*" is exactly one label, "WILDCARD:*.example.com" matches
	// a.example.com but neither example.com nor a.b.example.com).
	Match string `yaml:"match" json:"match"`
	// Server is a DNS address as in dns.direct (udp, tcp, tls, https, quic,
	// h3, or "system"), or "direct" / "remote" for those resolvers.
	Server string `yaml:"server" json:"server"`
	// Unknown keeps keys this version does not know, so saving a profile
	// written by a newer Linker does not drop them.
	Unknown map[string]any `yaml:",inline" json:"-"`
}

// DNS policy match kinds.
const (
	DNSMatchSuffix  = "suffix"
	DNSMatchRuleSet = "rule-set"
	DNSMatchGeoSite = "geosite"
	// DNSMatchWildcard is a pattern whose "*" labels match one label each.
	DNSMatchWildcard = "wildcard"
)

// DNS policy servers that name the profile's own resolvers.
const (
	DNSServerDirect = "direct"
	DNSServerRemote = "remote"
)

// SplitMatch returns the kind and value of a normalized Match.
func (d DNSPolicy) SplitMatch() (kind, value string) {
	if k, v, ok := strings.Cut(d.Match, ":"); ok {
		switch strings.ToUpper(k) {
		case "RULE-SET":
			return DNSMatchRuleSet, v
		case "GEOSITE":
			return DNSMatchGeoSite, v
		case "WILDCARD":
			return DNSMatchWildcard, v
		}
	}
	return DNSMatchSuffix, d.Match
}

// Matches reports whether a query name matches the policy. Rule sets and
// geosite categories cannot be checked here and never match.
func (d DNSPolicy) Matches(name string) bool {
	name = normalizeHostName(name)
	switch kind, v := d.SplitMatch(); kind {
	case DNSMatchSuffix:
		return name == v || strings.HasSuffix(name, "."+v)
	case DNSMatchWildcard:
		return WildcardMatch(v, name)
	}
	return false
}

// validWildcard reports whether p is a wildcard pattern: dot-separated
// labels, each "*" or a domain label, with at least one "*".
func validWildcard(p string) bool {
	if p == "" || len(p) > 253 || !strings.Contains(p, "*") {
		return false
	}
	for _, l := range strings.Split(p, ".") {
		if l == "*" {
			continue
		}
		if l == "" || strings.Contains(l, "*") || !validDomain(l) {
			return false
		}
	}
	return true
}

// WildcardMatch reports whether name matches pattern label for label, a
// "*" label matching any one label (mihomo's wildcard).
func WildcardMatch(pattern, name string) bool {
	pl, nl := strings.Split(pattern, "."), strings.Split(normalizeHostName(name), ".")
	if len(pl) != len(nl) {
		return false
	}
	for i, l := range pl {
		if nl[i] == "" || (l != "*" && l != nl[i]) {
			return false
		}
	}
	return true
}

// WildcardRegex is the regular expression of a wildcard pattern, for the
// core's domain_regex.
func WildcardRegex(pattern string) string {
	parts := strings.Split(pattern, ".")
	for i, l := range parts {
		if l == "*" {
			parts[i] = "[^.]+"
		} else {
			parts[i] = regexp.QuoteMeta(l)
		}
	}
	return "^" + strings.Join(parts, `\.`) + "$"
}

// NormalizeDNSMatch turns the Clash and Surge spellings of a DNS policy
// match into Linker's: "+.example.com", "*.example.com" and
// ".example.com" become "example.com", "geosite:cn" becomes "GEOSITE:cn"
// and "rule-set:x" becomes "RULE-SET:x". A pattern with "*" elsewhere
// ("www.*.example.com") becomes "WILDCARD:www.*.example.com".
func NormalizeDNSMatch(m string) string {
	m = strings.TrimSpace(m)
	if k, v, ok := strings.Cut(m, ":"); ok {
		switch strings.ToUpper(k) {
		case "RULE-SET", "RULESET":
			return "RULE-SET:" + strings.TrimSpace(v)
		case "GEOSITE":
			return "GEOSITE:" + strings.ToLower(strings.TrimSpace(v))
		case "WILDCARD":
			return "WILDCARD:" + strings.TrimSuffix(strings.ToLower(strings.TrimSpace(v)), ".")
		}
		return m
	}
	m = strings.ToLower(m)
	for _, p := range []string{"+.", "*.", "."} {
		if strings.HasPrefix(m, p) && !strings.Contains(m[len(p):], "*") {
			return strings.TrimPrefix(m, p)
		}
	}
	m = strings.TrimSuffix(m, ".")
	if strings.Contains(m, "*") {
		return "WILDCARD:" + m
	}
	return m
}

// normalizeHostName lower-cases a hosts key and drops a trailing dot.
func normalizeHostName(n string) string {
	return strings.TrimSuffix(strings.ToLower(strings.TrimSpace(n)), ".")
}

// normalizeHosts lower-cases hosts names and trims their values.
func normalizeHosts(h map[string]HostValue) map[string]HostValue {
	if len(h) == 0 {
		return h
	}
	hosts := make(map[string]HostValue, len(h))
	for k, v := range h {
		vals := make(HostValue, 0, len(v))
		for _, s := range v {
			if s = strings.TrimSpace(s); s != "" {
				vals = append(vals, s)
			}
		}
		hosts[normalizeHostName(k)] = vals
	}
	return hosts
}

// Normalize lower-cases hosts names and rewrites DNS policy matches to
// Linker's spelling (see NormalizeDNSMatch).
func (d *DNS) Normalize() {
	// proxy is the default: written as nothing, so a profile that never
	// changed it stays as it was.
	d.RemoteDetour = strings.ToLower(strings.TrimSpace(d.RemoteDetour))
	if d.RemoteDetour == DNSRemoteProxy {
		d.RemoteDetour = ""
	}
	d.Hosts = normalizeHosts(d.Hosts)
	for i := range d.Policy {
		d.Policy[i].Match = NormalizeDNSMatch(d.Policy[i].Match)
		d.Policy[i].Server = strings.TrimSpace(d.Policy[i].Server)
	}
}

// HostMatch is how a hosts name matches queries.
type HostMatch string

// Host match kinds.
const (
	// HostExact matches the name itself.
	HostExact HostMatch = "exact"
	// HostSubdomains ("*.example.com") matches subdomains, not the name.
	HostSubdomains HostMatch = "subdomains"
	// HostDomainAndSubdomains ("+.example.com") matches both.
	HostDomainAndSubdomains HostMatch = "domain+subdomains"
)

// HostEntry is one validated hosts mapping.
type HostEntry struct {
	// Key is the name as written, e.g. "*.dev.test".
	Key string
	// Domain is the name without its wildcard prefix.
	Domain string
	Match  HostMatch
	// IPs are the addresses the name resolves to; empty for an alias.
	IPs []netip.Addr
	// Alias is the domain connections go to instead, when the entry maps
	// to a name. Aliases that lead to another hosts entry with addresses
	// are flattened into IPs.
	Alias string
}

// Matches reports whether a query name matches the entry.
func (h HostEntry) Matches(name string) bool {
	name = normalizeHostName(name)
	switch h.Match {
	case HostExact:
		return name == h.Domain
	case HostSubdomains:
		return strings.HasSuffix(name, "."+h.Domain)
	default:
		return name == h.Domain || strings.HasSuffix(name, "."+h.Domain)
	}
}

// IPv4 returns the entry's IPv4 addresses.
func (h HostEntry) IPv4() []netip.Addr {
	var out []netip.Addr
	for _, ip := range h.IPs {
		if ip.Is4() {
			out = append(out, ip)
		}
	}
	return out
}

// IPv6 returns the entry's IPv6 addresses.
func (h HostEntry) IPv6() []netip.Addr {
	var out []netip.Addr
	for _, ip := range h.IPs {
		if !ip.Is4() {
			out = append(out, ip)
		}
	}
	return out
}

func validDomain(d string) bool {
	if d == "" || len(d) > 253 || strings.HasPrefix(d, ".") || strings.HasSuffix(d, ".") || strings.Contains(d, "..") {
		return false
	}
	for _, r := range d {
		switch {
		case r >= 'a' && r <= 'z', r >= '0' && r <= '9', r == '-', r == '.', r == '_':
		default:
			return false
		}
	}
	return true
}

// hostEntries validates dns.hosts and orders it by precedence: exact names
// first, then wildcards from the most specific (longest) domain.
func hostEntries(hosts map[string]HostValue) ([]HostEntry, []error) {
	var errs []error
	var out []HostEntry
	for key, vals := range hosts {
		e := HostEntry{Key: key, Domain: key, Match: HostExact}
		switch {
		case strings.HasPrefix(key, "*."):
			e.Domain, e.Match = key[2:], HostSubdomains
		case strings.HasPrefix(key, "+."):
			e.Domain, e.Match = key[2:], HostDomainAndSubdomains
		}
		if !validDomain(e.Domain) {
			errs = append(errs, fmt.Errorf("dns.hosts %q: want a domain, *.domain or +.domain", key))
			continue
		}
		if len(vals) == 0 {
			errs = append(errs, fmt.Errorf("dns.hosts %q: no address or domain", key))
			continue
		}
		bad := false
		for _, v := range vals {
			ip, err := netip.ParseAddr(v)
			if err == nil {
				e.IPs = append(e.IPs, ip.Unmap())
				continue
			}
			alias := normalizeHostName(v)
			if !validDomain(alias) {
				errs = append(errs, fmt.Errorf("dns.hosts %q: %q is not an IP address or a domain", key, v))
				bad = true
				break
			}
			if len(vals) > 1 {
				errs = append(errs, fmt.Errorf("dns.hosts %q: a name maps to IP addresses or to one domain, not both", key))
				bad = true
				break
			}
			if alias == e.Domain {
				errs = append(errs, fmt.Errorf("dns.hosts %q: maps to itself", key))
				bad = true
				break
			}
			e.Alias = alias
		}
		if !bad {
			out = append(out, e)
		}
	}
	slices.SortFunc(out, func(a, b HostEntry) int {
		if (a.Match == HostExact) != (b.Match == HostExact) {
			if a.Match == HostExact {
				return -1
			}
			return 1
		}
		if len(a.Domain) != len(b.Domain) {
			return len(b.Domain) - len(a.Domain)
		}
		return strings.Compare(a.Key, b.Key)
	})
	// An alias whose target is itself mapped to addresses resolves to those
	// addresses: the core asks the direct resolver for an alias target, not
	// the hosts list, so follow the chain here.
	for i := range out {
		seen := map[string]bool{out[i].Key: true}
		for out[i].Alias != "" {
			t, ok := LookupHost(out, out[i].Alias)
			if !ok || seen[t.Key] {
				if ok {
					errs = append(errs, fmt.Errorf("dns.hosts %q: aliases form a loop", out[i].Key))
				}
				break
			}
			seen[t.Key] = true
			if len(t.IPs) > 0 {
				out[i].IPs, out[i].Alias = t.IPs, ""
				break
			}
			out[i].Alias = t.Alias
		}
	}
	return out, errs
}

// LookupHost returns the hosts entry that answers name, by precedence.
func LookupHost(entries []HostEntry, name string) (HostEntry, bool) {
	for _, e := range entries {
		if e.Matches(name) {
			return e, true
		}
	}
	return HostEntry{}, false
}

// CheckDNSServer validates a DNS server address: "system" (or "local"), a
// bare IP, or udp/tcp/tls/https/quic/h3 URL.
func CheckDNSServer(addr string) error {
	if addr == "system" || addr == "local" {
		return nil
	}
	if addr == "" {
		return fmt.Errorf("empty DNS server")
	}
	if !strings.Contains(addr, "://") {
		addr = "udp://" + addr
	}
	u, err := url.Parse(addr)
	if err != nil || u.Hostname() == "" {
		return fmt.Errorf("DNS server %q: want an address such as 1.1.1.1, tls://8.8.8.8 or https://1.1.1.1/dns-query", addr)
	}
	switch u.Scheme {
	case "udp", "tcp", "tls", "https", "quic", "h3":
	default:
		return fmt.Errorf("DNS server %q: scheme %q, want udp, tcp, tls, https, quic or h3", addr, u.Scheme)
	}
	return nil
}

// How dns.remote is reached (DNS.RemoteDetour).
const (
	DNSRemoteProxy  = "proxy"
	DNSRemoteDirect = "direct"
)

// RemoteDirect says whether the remote resolvers are asked directly
// rather than through the proxy (a resolver on this computer always is:
// IsLoopbackDNS).
func (d DNS) RemoteDirect() bool { return d.RemoteDetour == DNSRemoteDirect }

// IsLoopbackDNS says whether a DNS server's host is this computer:
// 127.0.0.0/8, ::1 or localhost. Through a proxy it would be the proxy
// server's own, which cannot answer.
func IsLoopbackDNS(host string) bool {
	host = strings.Trim(strings.ToLower(host), "[]")
	if host == "localhost" || strings.HasSuffix(host, ".localhost") {
		return true
	}
	a, err := netip.ParseAddr(host)
	return err == nil && a.Unmap().IsLoopback()
}

// DNSServerHost is the host of a DNS server address ("1.1.1.1",
// "tls://dns.google", "127.0.0.1:5335"); "" for system and for one that
// does not parse.
func DNSServerHost(addr string) string {
	if addr == "system" || addr == "local" {
		return ""
	}
	if !strings.Contains(addr, "://") {
		addr = "udp://" + addr
	}
	u, err := url.Parse(addr)
	if err != nil {
		return ""
	}
	return u.Hostname()
}

// checkDNS validates hosts and DNS policies of p.
func (p *Profile) checkDNS(ruleSets map[string]bool) ([]HostEntry, []error) {
	hosts, errs := hostEntries(p.DNS.Hosts)
	switch p.DNS.RemoteDetour {
	case "", DNSRemoteProxy, DNSRemoteDirect:
	default:
		errs = append(errs, fmt.Errorf("dns.remote_detour %q: want %s or %s", p.DNS.RemoteDetour, DNSRemoteProxy, DNSRemoteDirect))
	}
	for _, s := range p.DNS.Remote {
		if err := CheckDNSServer(s); err != nil {
			errs = append(errs, fmt.Errorf("dns.remote: %w", err))
		}
	}
	for _, s := range p.DNS.Direct {
		if err := CheckDNSServer(s); err != nil {
			errs = append(errs, fmt.Errorf("dns.direct: %w", err))
		}
	}
	for _, s := range p.DNS.ProxyServer {
		if err := CheckDNSServer(s); err != nil {
			errs = append(errs, fmt.Errorf("dns.proxy_server: %w", err))
		}
	}
	for i, pol := range p.DNS.Policy {
		kind, v := pol.SplitMatch()
		switch {
		case v == "":
			errs = append(errs, fmt.Errorf("dns.policy[%d]: match is empty", i))
		case kind == DNSMatchSuffix && !validDomain(v):
			errs = append(errs, fmt.Errorf("dns.policy[%d]: match %q, want a domain suffix, RULE-SET:<name>, GEOSITE:<category> or WILDCARD:<pattern>", i, pol.Match))
		case kind == DNSMatchWildcard && !validWildcard(v):
			errs = append(errs, fmt.Errorf("dns.policy[%d]: wildcard %q, want labels separated by dots, each * (one label) or a name, as in *.example.com", i, v))
		case kind == DNSMatchRuleSet && !ruleSets[v]:
			errs = append(errs, fmt.Errorf("dns.policy[%d]: unknown rule set %q", i, v))
		}
		switch pol.Server {
		case DNSServerDirect, DNSServerRemote:
		default:
			if err := CheckDNSServer(pol.Server); err != nil {
				errs = append(errs, fmt.Errorf("dns.policy[%d]: %w", i, err))
			}
		}
	}
	return hosts, errs
}
