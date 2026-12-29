package profile

import (
	"fmt"
	"maps"
	"net/netip"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/chenhg5/linker/internal/node"
)

// SubRouting is what a subscription with rules_and_groups brings besides
// its lines: the provider's policy groups, rules and rule lists, ready to
// lay over a profile as a module. Rules name the groups by their names
// here (Renamed says which changed), the profile's groups or lines,
// DIRECT or REJECT; the caller sends any other policy where the module's
// Via says, as for any module.
type SubRouting struct {
	Groups   []Group
	Rules    []string
	RuleSets []RuleSet
	Skipped  []ModuleSkip
	// Renamed are groups that took another name, because another
	// subscription's group has theirs: provider name -> name here.
	Renamed map[string]string
}

// Sections of a Clash config, as skips name them.
const (
	SectionProxyGroups   = "proxy-groups"
	SectionRules         = "rules"
	SectionRuleProviders = "rule-providers"
)

// SubRoutingInput is what SubscriptionRouting needs to know of the
// profile it will lay over.
type SubRoutingInput struct {
	// Sub is the subscription (its name and SkipGroups).
	Sub Subscription
	// Lines maps a line's name in the subscription (the provider's) to
	// its name in the profile, for the lines the profile keeps.
	Lines map[string]string
	// Yours says whether the person's profile has a group or line of
	// this name: theirs wins.
	Yours func(name string) bool
	// Others says whether another subscription's routing, laid before
	// this one, has a group of this name: this one's takes another.
	Others func(name string) bool
	// First says whether another subscription that brings rules and
	// groups, and came first (was added earlier), brings a group of this
	// name, whether its module is on or off and wherever it is in the
	// module list: this one's takes "<name> (<subscription>)" then, so
	// switching modules off or moving them does not rename groups (nor
	// move a pick or a rule from one subscription's group to another's).
	// Nil: none.
	First func(name string) bool
	// RuleSet is the profile's rule list of this name, if any.
	RuleSet func(name string) (RuleSet, bool)
	// OtherSet is the rule list of this name another subscription's
	// routing, laid before this one, brings, if any.
	OtherSet func(name string) (RuleSet, bool)
}

// Limits on what a subscription's routing may bring.
const (
	// MaxSubRuleSets is how many rule lists one subscription's rules may
	// use; rules naming more are skipped.
	MaxSubRuleSets = 64
	// MinSubRuleSetInterval is the shortest update interval of a rule
	// list a subscription brings.
	MinSubRuleSetInterval = time.Hour
	// MinSubGroupInterval is the shortest test interval of a group a
	// subscription brings.
	MinSubGroupInterval = time.Minute
)

// SubGroupName is the name group takes when another subscription's
// routing, laid before, has a group of its name: the group's name, then
// the subscription's. It does not change with the order or content of
// the other subscriptions, so choices and copies made under it stay.
func SubGroupName(group, sub string) string {
	return group + " (" + sub + ")"
}

// SubscriptionRouting converts a subscription's Clash routing (see
// SubRouting). A group whose members are all gone, a relay, an option
// Linker lacks and a rule it cannot carry are skipped with a reason, as a
// module's parts are; the provider's final rule (MATCH) is never taken:
// the person's own stays.
func SubscriptionRouting(c *node.ClashRouting, in SubRoutingInput) SubRouting {
	var out SubRouting
	if c == nil {
		return out
	}
	skipped := func(section string, line int, code, key string) {
		out.Skipped = append(out.Skipped, skip(section, line, code, key))
	}

	// Rule lists: the provider's http lists, at a public address. One the
	// person has under the same name is used when it is the same list,
	// and so is one another subscription brings; else the provider's is
	// left out (and the rules naming it). Only lists the rules taken use
	// are brought, at most MaxSubRuleSets, updated at most hourly.
	type candidate struct {
		rs    RuleSet
		bring bool // not the person's own: this routing brings it
	}
	lists := map[string]candidate{}
	for _, name := range slices.Sorted(maps.Keys(c.RuleProviders)) {
		rs, w := clashRuleSet(name, c.RuleProviders[name])
		if w != nil {
			skipped(SectionRuleProviders, 0, "rule_provider", name)
			continue
		}
		if !publicListURL(rs.URL) {
			skipped(SectionRuleProviders, 0, "rule_provider_address", name)
			continue
		}
		if d, err := time.ParseDuration(rs.Interval); err == nil && d < MinSubRuleSetInterval {
			rs.Interval = MinSubRuleSetInterval.String()
		}
		if mine, ok := in.RuleSet(name); ok {
			if mine.URL != rs.URL {
				skipped(SectionRuleProviders, 0, "rule_set_taken", name)
				continue
			}
			lists[name] = candidate{rs: rs}
			continue
		}
		if in.OtherSet != nil {
			if other, ok := in.OtherSet(name); ok && other.URL != rs.URL {
				skipped(SectionRuleProviders, 0, "rule_set_taken_sub", name)
				continue
			}
		}
		lists[name] = candidate{rs: rs, bring: true}
	}
	var used []string // lists the rules taken use, in order

	// Groups: names first, so members and rules can name any of them.
	removed := map[string]bool{}
	for _, g := range in.Sub.SkipGroups {
		removed[g] = true
	}
	names := map[string]string{} // provider name -> name here, for groups taken
	// mine: provider name -> the person's group that stands for it (one
	// of the same name, or their copy under the name it had here).
	mine := map[string]string{}
	taken := map[string]bool{}
	var order []string
	for i, g := range c.ProxyGroups {
		name := strings.TrimSpace(fmt.Sprint(g["name"]))
		stable := SubGroupName(name, in.Sub.Name)
		switch {
		case name == "" || g["name"] == nil:
			skipped(SectionProxyGroups, i+1, "invalid_group", "")
			continue
		case names[name] != "" || slices.Contains(order, name) || mine[name] != "":
			skipped(SectionProxyGroups, i+1, "invalid_group", name)
			continue
		case removed[name] || removed[stable]:
			skipped(SectionProxyGroups, i+1, "group_removed", name)
			continue
		case in.Yours(name):
			mine[name] = name
			skipped(SectionProxyGroups, i+1, "group_name_taken", name)
			continue
		case in.Yours(stable):
			mine[name] = stable
			skipped(SectionProxyGroups, i+1, "group_name_taken", stable)
			continue
		case fmt.Sprint(g["type"]) == "relay":
			skipped(SectionProxyGroups, i+1, "relay", name)
			continue
		}
		here := name
		if in.Others(here) || taken[here] || (in.First != nil && in.First(here)) {
			here = stable
			for n := 2; in.Others(here) || in.Yours(here) || taken[here]; n++ {
				here = stable + " " + strconv.Itoa(n)
			}
		}
		if here != name {
			if out.Renamed == nil {
				out.Renamed = map[string]string{}
			}
			out.Renamed[name] = here
		}
		names[name] = here
		taken[here] = true
		order = append(order, name)
	}
	byName := map[string]map[string]any{}
	at := map[string]int{}
	for i, g := range c.ProxyGroups {
		name := strings.TrimSpace(fmt.Sprint(g["name"]))
		if _, ok := names[name]; ok {
			if _, dup := byName[name]; !dup {
				byName[name], at[name] = g, i+1
			}
		}
	}
	// A group with no member left is left out, and so are members naming
	// it: repeat until none goes.
	members := map[string][]string{}
	for _, name := range order {
		g := byName[name]
		for _, m := range stringList(node.ClashProxy(g)["proxies"]) {
			members[name] = append(members[name], normalizePolicy(m))
		}
		if len(stringList(node.ClashProxy(g)["use"])) > 0 {
			skipped(SectionProxyGroups, at[name], "group_provider", name)
		}
	}
	live := func(m string) bool {
		if m == PolicyDirect || m == PolicyReject {
			return true
		}
		if _, ok := names[m]; ok {
			return true
		}
		return mine[m] != "" || in.Lines[m] != ""
	}
	for changed := true; changed; {
		changed = false
		for _, name := range order {
			if _, ok := names[name]; !ok {
				continue
			}
			if !slices.ContainsFunc(members[name], live) {
				delete(names, name)
				skipped(SectionProxyGroups, at[name], "group_empty", name)
				changed = true
			}
		}
	}
	for _, name := range order {
		here, ok := names[name]
		if !ok {
			continue
		}
		grp, warns := clashGroup(byName[name])
		grp.Name = here
		subGroupLimits(&grp)
		if len(warns) > 0 && grp.Type == GroupSelect && fmt.Sprint(byName[name]["type"]) != "select" {
			skipped(SectionProxyGroups, at[name], "group_type", fmt.Sprint(byName[name]["type"]))
		}
		for _, m := range members[name] {
			switch {
			case m == PolicyDirect || m == PolicyReject:
				grp.Proxies = append(grp.Proxies, m)
			case names[m] != "":
				grp.Proxies = append(grp.Proxies, names[m])
			case mine[m] != "":
				grp.Proxies = append(grp.Proxies, mine[m])
			case in.Lines[m] != "":
				grp.Proxies = append(grp.Proxies, in.Lines[m])
			}
		}
		grp.Proxies = slices.Compact(grp.Proxies)
		out.Groups = append(out.Groups, grp)
	}

	// Rules, in order, up to a module's limit.
	for i, line := range c.Rules {
		if len(out.Rules) == MaxModuleRules {
			skipped(SectionRules, 0, "too_many", strconv.Itoa(MaxModuleRules))
			break
		}
		r, err := ParseRule(line)
		if err != nil {
			skipped(SectionRules, i+1, "invalid_rule", "")
			continue
		}
		code, key := "", ""
		var need []string // lists this rule would add to used
		r.Walk(func(c Rule) {
			switch {
			case code != "":
			case c.Type == RuleRuleSet:
				if _, ok := lists[c.Value]; !ok {
					code, key = "rule_provider", c.Value
				} else if !slices.Contains(used, c.Value) && !slices.Contains(need, c.Value) {
					need = append(need, c.Value)
				}
			case c.Type == RuleInboundName:
				code = "invalid_rule"
			}
		})
		if code == "" && len(used)+len(need) > MaxSubRuleSets {
			code, key = "too_many_rule_sets", strconv.Itoa(MaxSubRuleSets)
		}
		switch {
		case r.Type == RuleMatch:
			code = "final"
		case r.Type == RuleSubRule:
			code = "sub_rule"
		}
		if code != "" {
			skipped(SectionRules, i+1, code, key)
			continue
		}
		used = append(used, need...)
		here, ok := names[r.Policy]
		if !ok {
			here, ok = mine[r.Policy]
		}
		if ok && here != r.Policy {
			out.Rules = append(out.Rules, withPolicy(r, here))
		} else {
			out.Rules = append(out.Rules, r.Line)
		}
	}
	for _, name := range used {
		if l := lists[name]; l.bring {
			out.RuleSets = append(out.RuleSets, l.rs)
		}
	}
	return out
}

// subGroupLimits keeps a subscription's group within what the core takes
// and what is reasonable to run unasked: tests at most once a minute,
// a timeout of at most a minute.
func subGroupLimits(g *Group) {
	if d, err := time.ParseDuration(g.Interval); err == nil && d < MinSubGroupInterval {
		g.Interval = MinSubGroupInterval.String()
	}
	g.Timeout = min(g.Timeout, 60000)
}

// publicListURL says whether a subscription's rule list may be fetched
// from u: http or https, at a name or address outside this computer and
// its networks. (A config served from afar decides it; the person's own
// lists may be anywhere.)
func publicListURL(u string) bool {
	pu, err := url.Parse(u)
	if err != nil || (pu.Scheme != "http" && pu.Scheme != "https") {
		return false
	}
	host := strings.TrimSuffix(strings.ToLower(pu.Hostname()), ".")
	if host == "" {
		return false
	}
	if a, err := netip.ParseAddr(host); err == nil {
		return PublicAddr(a)
	}
	if !strings.Contains(host, ".") {
		return false // localhost, a machine on the network, a number
	}
	for _, suffix := range []string{".localhost", ".local", ".lan", ".internal", ".home.arpa", ".localdomain", ".intranet", ".corp", ".home"} {
		if strings.HasSuffix(host, suffix) {
			return false
		}
	}
	// A dotted name of digits and hex is an address in another spelling.
	if strings.Trim(host, "0123456789.xabcdef") == "" && strings.ContainsAny(host, "0123456789") {
		return false
	}
	return true
}

// PublicListURL says whether a subscription's rule list may be fetched
// from u (publicListURL), for each redirect too.
func PublicListURL(u string) bool { return publicListURL(u) }

// Address ranges that are not public, beyond what netip reports, or that
// carry an IPv4 address inside (checked as that address).
var (
	cgnat       = netip.MustParsePrefix("100.64.0.0/10") // shared (RFC 6598): carriers', VPNs' (Tailscale)
	thisNetwork = netip.MustParsePrefix("0.0.0.0/8")
	ietfV4      = netip.MustParsePrefix("192.0.0.0/24")
	benchV4     = netip.MustParsePrefix("198.18.0.0/15")
	siteLocal   = netip.MustParsePrefix("fec0::/10")
	nat64       = netip.MustParsePrefix("64:ff9b::/96")
	nat64Local  = netip.MustParsePrefix("64:ff9b:1::/48")
	sixToFour   = netip.MustParsePrefix("2002::/16")
	teredo      = netip.MustParsePrefix("2001::/32")
	discardV6   = netip.MustParsePrefix("100::/64")
)

// PublicAddr says whether a is a public address: not loopback, private,
// link-local, shared (CGNAT), benchmarking, multicast or unspecified, in
// IPv4 or IPv6, nor such an IPv4 address carried in IPv6 (mapped, NAT64,
// 6to4). Site-local, local NAT64 and Teredo addresses are refused.
func PublicAddr(a netip.Addr) bool {
	a = a.Unmap()
	if a.Is6() {
		b := a.As16()
		switch {
		case nat64.Contains(a):
			return PublicAddr(netip.AddrFrom4([4]byte(b[12:16])))
		case sixToFour.Contains(a):
			return PublicAddr(netip.AddrFrom4([4]byte(b[2:6])))
		case nat64Local.Contains(a), siteLocal.Contains(a), teredo.Contains(a), discardV6.Contains(a):
			return false
		}
	}
	for _, p := range []netip.Prefix{cgnat, thisNetwork, ietfV4, benchV4} {
		if p.Contains(a) {
			return false
		}
	}
	return a.IsGlobalUnicast() && !a.IsPrivate()
}

// withPolicy is r's line with another policy.
func withPolicy(r Rule, policy string) string {
	body, nr := strings.CutSuffix(r.Line, ",no-resolve")
	body = strings.TrimSuffix(body, ","+r.Policy)
	line := body + "," + policy
	if nr {
		line += ",no-resolve"
	}
	return line
}
