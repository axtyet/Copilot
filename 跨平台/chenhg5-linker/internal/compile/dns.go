package compile

import (
	"fmt"
	"net/netip"
	"strings"

	"github.com/chenhg5/linker/internal/profile"
)

// hostsTTL is how long apps may keep a hosts answer (seconds): short, so
// an edited mapping takes effect soon.
const hostsTTL = 60

// TagDNSPolicy prefixes the servers dns.policy entries name.
const TagDNSPolicy = "dns-policy-"

// Keep existing rule priority: only a rule already choosing DIRECT gets this
// narrower route. In particular, preceding REJECT/proxy rules still win.
func (c *compiler) tailnetDirectRule(cond obj) obj {
	if c.tailnetDirectTag == "" {
		return nil
	}
	m := obj{"ip_cidr": []string{"100.64.0.0/10", "fd7a:115c:a1e0::/48"}, "network": []string{"tcp", "udp"}}
	var entries []profile.HostEntry
	for _, group := range aliasGroups(c.r.Hosts) {
		entries = append(entries, group.entries...)
	}
	if len(entries) > 0 {
		exclude := hostMatcher(entries...)
		exclude["invert"] = true
		m = obj{"type": "logical", "mode": "and", "rules": []any{exclude, m}}
	}
	if cond != nil {
		m = obj{"type": "logical", "mode": "and", "rules": []any{clone(cond), m}}
	}
	m["action"], m["outbound"] = "route", c.tailnetDirectTag
	return m
}

// tailnetDirectResolves applies DNS policy first, then the ordinary DIRECT
// resolver for remaining unresolved names. The second rule must not overwrite
// policy/hosts answers or resolve an address that an earlier rule supplied.
func (c *compiler) tailnetDirectResolves(names, cond obj) []obj {
	unresolved := obj{"ip_cidr": []string{"0.0.0.0/0", "::/0"}, "invert": true}
	match := unresolved
	if cond != nil {
		match = obj{"type": "logical", "mode": "and", "rules": []any{clone(cond), unresolved}}
	}
	var rules []obj
	if policy := policyResolve(names, clone(match).(obj)); policy != nil {
		rules = append(rules, policy)
	}
	fallback := obj{"type": "logical", "mode": "and", "rules": []any{
		clone(match), obj{"network": []string{"tcp", "udp"}},
	}}
	fallback["action"], fallback["server"] = "resolve", TagDNSDirect
	return append(rules, fallback)
}

func (c *compiler) deferredDirectRules(names, cond obj) []any {
	conditions := []any{
		clone(cond),
		obj{"ip_cidr": []string{"0.0.0.0/0", "::/0"}, "invert": true},
		obj{"domain_regex": ".+"},
		obj{"network": []string{"tcp", "udp"}},
	}
	match := func(parts []any, tag string) obj {
		return obj{"type": "logical", "mode": "and", "rules": parts, "action": "route", "outbound": tag}
	}
	var rules []any
	if names != nil {
		rules = append(rules, match(append([]any{clone(names)}, conditions...), c.deferredPolicyTag))
	}
	return append(rules, match(conditions, c.deferredDirectTag))
}

// hostMatcher is a DNS or route rule condition for hosts entries.
func hostMatcher(entries ...profile.HostEntry) obj {
	var exact, suffix []string
	for _, e := range entries {
		switch e.Match {
		case profile.HostExact:
			exact = append(exact, e.Domain)
		case profile.HostSubdomains:
			suffix = append(suffix, "."+e.Domain)
		default:
			// sing-box: a suffix without a leading dot matches the domain too.
			suffix = append(suffix, e.Domain)
		}
	}
	m := obj{}
	if len(exact) > 0 {
		m["domain"] = exact
	}
	if len(suffix) > 0 {
		m["domain_suffix"] = suffix
	}
	return m
}

// hostRecords are the answer records of an entry for one address family.
// A wildcard owner ("*.example.com.") is rewritten by the core to the name
// asked.
func hostRecords(e profile.HostEntry, ips []netip.Addr, typ string) []string {
	owner := e.Domain + "."
	if e.Match == profile.HostSubdomains {
		owner = "*." + owner
	}
	var out []string
	for _, ip := range ips {
		out = append(out, fmt.Sprintf("%s %d IN %s %s", owner, hostsTTL, typ, ip))
	}
	return out
}

// splitHosts turns each "+." entry into an exact and a subdomain entry,
// so every answer is owned by the name asked.
func splitHosts(entries []profile.HostEntry) []profile.HostEntry {
	var out []profile.HostEntry
	for _, e := range entries {
		if e.Match != profile.HostDomainAndSubdomains {
			out = append(out, e)
			continue
		}
		exact, sub := e, e
		exact.Match, sub.Match = profile.HostExact, profile.HostSubdomains
		out = append(out, exact, sub)
	}
	return out
}

// hostsDNSRules answer hosts names with their addresses (predefined
// answers): A and AAAA from the entry, an empty answer for any other
// type, so a mapped name never reaches an upstream server.
func hostsDNSRules(entries []profile.HostEntry) []any {
	all := ipHosts(entries)
	if len(all) == 0 {
		return nil // aliases: connections are redirected, see route()
	}
	var rules []any
	for _, e := range splitHosts(all) {
		for _, fam := range []struct {
			typ string
			ips []netip.Addr
		}{{"A", e.IPv4()}, {"AAAA", e.IPv6()}} {
			r := hostMatcher(e)
			r["query_type"] = []string{fam.typ}
			r["action"] = "predefined"
			if rec := hostRecords(e, fam.ips, fam.typ); len(rec) > 0 {
				r["answer"] = rec
			}
			rules = append(rules, r)
		}
	}
	other := hostMatcher(all...)
	other["action"] = "predefined"
	return append(rules, other)
}

// maxAliasTargets is how many alias targets compile without a warning:
// each target adds a copy of every routing rule.
const maxAliasTargets = 10

// aliasGroup is the hosts names that redirect to one target domain: all
// aliases to the same target share one copy of each routing rule.
type aliasGroup struct {
	target  string
	entries []profile.HostEntry
}

func aliasGroups(entries []profile.HostEntry) []aliasGroup {
	var out []aliasGroup
	idx := map[string]int{}
	for _, e := range entries {
		if e.Alias == "" {
			continue
		}
		i, ok := idx[e.Alias]
		if !ok {
			i = len(out)
			idx[e.Alias] = i
			out = append(out, aliasGroup{target: e.Alias})
		}
		out[i].entries = append(out[i].entries, e)
	}
	return out
}

// ipHosts are the hosts entries with addresses.
func ipHosts(entries []profile.HostEntry) []profile.HostEntry {
	var out []profile.HostEntry
	for _, e := range entries {
		if len(e.IPs) > 0 {
			out = append(out, e)
		}
	}
	return out
}

// withAliases precedes a route rule with one copy per alias target that
// matches only alias names and sends the connection to the target. The
// rule's own conditions are checked against the name the app asked for;
// only the chosen rule redirects, so later rules are unaffected.
func withAliases(groups []aliasGroup, cond obj, action obj) []any {
	var out []any
	if action["action"] != "route" {
		return nil // reject needs no redirect
	}
	for _, g := range groups {
		r := obj{}
		if cond == nil {
			r = hostMatcher(g.entries...)
		} else {
			r["type"], r["mode"] = "logical", "and"
			r["rules"] = []any{hostMatcher(g.entries...), cond}
		}
		for k, v := range action {
			r[k] = v
		}
		r["override_address"] = g.target
		out = append(out, r)
	}
	return out
}

// policyServer returns the tag of the server a dns.policy entry names,
// adding a server for an address the first time.
func (c *compiler) policyServer(addr string, servers *[]any, have map[string]string, final string) (string, error) {
	switch addr {
	case profile.DNSServerDirect:
		return TagDNSDirect, nil
	case profile.DNSServerRemote:
		return final, nil // the remote resolver, or direct when there is none
	}
	if tag, ok := have[addr]; ok {
		return tag, nil
	}
	tag := fmt.Sprintf("%s%d", TagDNSPolicy, len(have)+1)
	s, err := c.dnsServer(tag, addr)
	if err != nil {
		return "", err
	}
	have[addr] = tag
	if c.r.TUN && s["type"] == "local" && !c.mobile() {
		*servers = append(*servers, c.systemResolver(tag)...) // see the direct server
		return tag, nil
	}
	*servers = append(*servers, s)
	return tag, nil
}

// policyDNSRules send dns.policy names to their servers, in order.
func (c *compiler) policyDNSRules(servers *[]any, final string) ([]any, error) {
	have := map[string]string{}
	var rules []any
	for i, pol := range c.r.DNS.Policy {
		tag, err := c.policyServer(pol.Server, servers, have, final)
		if err != nil {
			return nil, fmt.Errorf("dns.policy[%d]: %w", i, err)
		}
		kind, v := pol.SplitMatch()
		r := obj{"server": tag}
		switch kind {
		case profile.DNSMatchRuleSet:
			r["rule_set"] = c.userRuleSet(v)
		case profile.DNSMatchGeoSite:
			r["rule_set"] = c.geoSite(strings.ToLower(v))
		case profile.DNSMatchWildcard:
			r["domain_regex"] = profile.WildcardRegex(v)
		default:
			r["domain_suffix"] = v
		}
		rules = append(rules, r)
	}
	return rules, nil
}

// Quad100 needs a live interface check, even if its answer is in the DNS
// cache. Scope that bypass to the rule or explicit resolver that uses it.
func configureQuad100Caching(dns, route obj) {
	protected := map[any]bool{}
	for _, raw := range dns["servers"].([]any) {
		server := raw.(obj)
		if server["type"] == TypeTailscaleDNS {
			protected[server["tag"]] = true
		}
	}
	if len(protected) == 0 {
		return
	}
	disable := func(m obj) {
		m["disable_cache"], m["disable_optimistic_cache"] = true, true
	}
	dnsRules, _ := dns["rules"].([]any)
	for _, raw := range dnsRules {
		if rule := raw.(obj); protected[rule["server"]] {
			disable(rule) // includes evaluate and policy aliases
		}
	}
	if final := dns["final"]; protected[final] {
		// sing-box's implicit final cannot carry query options. This
		// catch-all is after hosts, policy, evaluate and FakeIP rules.
		fallback := obj{"domain_regex": "^", "server": final}
		disable(fallback)
		dnsRules = append(dnsRules, fallback)
	}
	if len(dnsRules) > 0 {
		dns["rules"] = dnsRules
	}
	for _, raw := range route["rules"].([]any) {
		rule := raw.(obj)
		if rule["action"] == "resolve" && protected[rule["server"]] {
			disable(rule)
		}
	}
	if resolver := route["default_domain_resolver"].(obj); protected[resolver["server"]] {
		disable(resolver)
	}
	for _, raw := range dns["servers"].([]any) {
		server := raw.(obj)
		if tag, ok := server["domain_resolver"].(string); ok && protected[tag] {
			resolver := obj{"server": tag}
			disable(resolver)
			server["domain_resolver"] = resolver
		}
	}
}

// policyNames matches the dns.policy names whose server is not the direct
// resolver, or is nil when there are none.
func (c *compiler) policyNames() obj {
	var ms []any
	for _, pol := range c.r.DNS.Policy {
		if pol.Server == profile.DNSServerDirect {
			continue // the default resolver asks that server already
		}
		kind, v := pol.SplitMatch()
		m := obj{}
		switch kind {
		case profile.DNSMatchRuleSet:
			m["rule_set"] = c.userRuleSet(v)
		case profile.DNSMatchGeoSite:
			m["rule_set"] = c.geoSite(strings.ToLower(v))
		case profile.DNSMatchWildcard:
			m["domain_regex"] = profile.WildcardRegex(v)
		default:
			m["domain_suffix"] = v
		}
		ms = append(ms, m)
	}
	switch len(ms) {
	case 0:
		return nil
	case 1:
		return ms[0].(obj)
	}
	return obj{"type": "logical", "mode": "or", "rules": ms}
}

// policyResolve is a route rule that looks up the dns.policy names among
// connections matching cond (nil: all of them) before they go DIRECT.
//
// The direct outbound resolves names with the route's default resolver,
// which asks dns-direct and skips the DNS rules, so a name only its policy
// server knows (an internal domain) would not resolve. A resolve action
// without a server goes through the DNS rules, which send the name to its
// policy server (hosts still come first). It is limited to connections the
// rules send DIRECT: once resolved, sing-box dials the addresses whatever
// the outbound, so a proxy would get the address instead of the name. A
// rule naming a group that selects DIRECT is not covered; the selection
// changes at run time without compiling again.
func policyResolve(names, cond obj) obj {
	if names == nil {
		return nil
	}
	r := obj{"type": "logical", "mode": "and", "rules": []any{names, cond}}
	if cond == nil {
		r = clone(names).(obj)
	}
	r["action"] = "resolve"
	return r
}

// clone copies the maps and slices of a compiled rule, so a copy can be
// changed or emitted twice.
func clone(v any) any {
	switch v := v.(type) {
	case obj:
		o := obj{}
		for k, x := range v {
			o[k] = clone(x)
		}
		return o
	case []any:
		s := make([]any, len(v))
		for i, x := range v {
			s[i] = clone(x)
		}
		return s
	}
	return v
}
