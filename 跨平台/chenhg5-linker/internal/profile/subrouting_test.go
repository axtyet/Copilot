package profile

import (
	"fmt"
	"net/netip"
	"reflect"
	"slices"
	"testing"

	"github.com/chenhg5/linker/internal/node"
	"gopkg.in/yaml.v3"
)

const providerConfig = `
proxies:
  - {name: HK 1, type: ss, server: 1.1.1.1, port: 1, cipher: aes-128-gcm, password: p}
  - {name: HK 2, type: ss, server: 1.1.1.2, port: 1, cipher: aes-128-gcm, password: p}
  - {name: US 1, type: ss, server: 1.1.1.3, port: 1, cipher: aes-128-gcm, password: p}
proxy-groups:
  - {name: Proxy, type: select, proxies: [Auto, HK 1, HK 2, US 1, DIRECT]}
  - {name: Auto, type: url-test, proxies: [HK 1, HK 2, US 1], url: "http://cp.cloudflare.com", interval: 300}
  - {name: Streaming, type: select, proxies: [US 1, Proxy]}
  - {name: Only US, type: fallback, proxies: [US 1]}
  - {name: Chain, type: relay, proxies: [HK 1, US 1]}
  - {name: Mine, type: select, proxies: [HK 1]}
  - {name: Odd, type: consistent-hashing-thing, proxies: [HK 1]}
  - {name: Providers, type: select, use: [their-provider], proxies: [HK 2]}
rule-providers:
  ads: {type: http, behavior: domain, url: "https://lists.example.com/ads.txt", interval: 86400}
  fast: {type: http, behavior: domain, format: mrs, url: "https://lists.example.com/fast.mrs"}
  same: {type: http, behavior: domain, url: "https://lists.example.com/same.txt"}
  other: {type: http, behavior: domain, url: "https://lists.example.com/other.txt"}
rules:
  - RULE-SET,ads,REJECT
  - RULE-SET,fast,DIRECT
  - RULE-SET,same,Proxy
  - RULE-SET,other,Proxy
  - DOMAIN-SUFFIX,netflix.com,Streaming
  - DOMAIN-SUFFIX,us.example,Only US
  - DOMAIN,chain.example,Chain
  - DOMAIN,mine.example,Mine
  - SUB-RULE,(NETWORK,udp),udp-table
  - IN-NAME,lan,DIRECT
  - NOT-A-RULE
  - GEOIP,CN,DIRECT
  - MATCH,Proxy
`

func providerRouting(t *testing.T) *node.ClashRouting {
	t.Helper()
	res, err := node.ParseSubscription([]byte(providerConfig))
	if err != nil {
		t.Fatal(err)
	}
	if res.Routing == nil || len(res.Nodes) != 3 {
		t.Fatalf("routing %v, %d lines", res.Routing, len(res.Nodes))
	}
	return res.Routing
}

func routingInput(lines map[string]string) SubRoutingInput {
	mine := map[string]bool{"Mine": true}
	sets := map[string]RuleSet{
		"same":  {Name: "same", URL: "https://lists.example.com/same.txt"},
		"other": {Name: "other", URL: "https://elsewhere.example.com/other.txt"},
	}
	return SubRoutingInput{
		Sub:     Subscription{Name: "Air", RulesAndGroups: true},
		Lines:   lines,
		Yours:   func(n string) bool { return mine[n] },
		Others:  func(string) bool { return false },
		RuleSet: func(n string) (RuleSet, bool) { rs, ok := sets[n]; return rs, ok },
	}
}

func TestSubscriptionRouting(t *testing.T) {
	// The person renamed and filtered: HK 2 is out, US 1 is "🇺🇸 US 1".
	lines := map[string]string{"HK 1": "HK 1", "US 1": "🇺🇸 US 1"}
	out := SubscriptionRouting(providerRouting(t), routingInput(lines))

	groups := map[string]Group{}
	var names []string
	for _, g := range out.Groups {
		groups[g.Name] = g
		names = append(names, g.Name)
	}
	if want := []string{"Proxy", "Auto", "Streaming", "Only US", "Odd"}; !slices.Equal(names, want) {
		t.Fatalf("groups %q, want %q", names, want)
	}
	if got := groups["Proxy"].Proxies; !slices.Equal(got, []string{"Auto", "HK 1", "🇺🇸 US 1", "DIRECT"}) {
		t.Fatalf("Proxy members %q", got)
	}
	if a := groups["Auto"]; a.Type != GroupURLTest || a.Interval != "300s" || a.URL != "http://cp.cloudflare.com" {
		t.Fatalf("Auto %+v", a)
	}
	if got := groups["Streaming"].Proxies; !slices.Equal(got, []string{"🇺🇸 US 1", "Proxy"}) {
		t.Fatalf("Streaming members %q", got)
	}
	if g := groups["Odd"]; g.Type != GroupSelect {
		t.Fatalf("Odd %+v", g)
	}

	wantRules := []string{
		"RULE-SET,ads,REJECT",
		"RULE-SET,same,Proxy",
		"DOMAIN-SUFFIX,netflix.com,Streaming",
		"DOMAIN-SUFFIX,us.example,Only US",
		"DOMAIN,chain.example,Chain", // relay left out: the caller sends it to Via
		"DOMAIN,mine.example,Mine",   // the person's own group
		"GEOIP,CN,DIRECT",
	}
	if !slices.Equal(out.Rules, wantRules) {
		t.Fatalf("rules\n%q\nwant\n%q", out.Rules, wantRules)
	}
	// "same" is the person's own list (one address): used, not added.
	if len(out.RuleSets) != 1 || out.RuleSets[0].Name != "ads" || out.RuleSets[0].Interval != "86400s" {
		t.Fatalf("rule sets %+v", out.RuleSets)
	}

	codes := map[string]bool{}
	for _, s := range out.Skipped {
		codes[s.Code+":"+s.Key] = true
		if s.Reason == "" {
			t.Errorf("skip %+v without reason", s)
		}
	}
	for _, want := range []string{
		"rule_provider:fast", "rule_set_taken:other", "relay:Chain", "group_name_taken:Mine",
		"group_type:consistent-hashing-thing", "group_provider:Providers", "group_empty:Providers",
		"rule_provider:other", "sub_rule:", "invalid_rule:", "final:",
	} {
		if !codes[want] {
			t.Errorf("no skip %s in %v", want, codes)
		}
	}
}

// A group whose lines are all filtered out goes, and so do members
// naming it; rules naming it are left for the caller's Via.
func TestSubscriptionRoutingEmptyGroups(t *testing.T) {
	out := SubscriptionRouting(providerRouting(t), routingInput(map[string]string{"HK 1": "HK 1", "HK 2": "HK 2"}))
	for _, g := range out.Groups {
		if g.Name == "Only US" || g.Name == "Streaming" && len(g.Proxies) != 1 {
			t.Fatalf("group %+v", g)
		}
	}
	found := false
	for _, s := range out.Skipped {
		found = found || s.Code == "group_empty" && s.Key == "Only US"
	}
	if !found {
		t.Fatalf("skipped %+v", out.Skipped)
	}
}

// The person's removed groups stay out; a group another subscription
// has takes the name with its subscription's, and its rules and members
// follow.
func TestSubscriptionRoutingRemovedAndRenamed(t *testing.T) {
	in := routingInput(map[string]string{"HK 1": "HK 1", "HK 2": "HK 2", "US 1": "US 1"})
	in.Sub.SkipGroups = []string{"Streaming"}
	in.Others = func(n string) bool { return n == "Auto" }
	out := SubscriptionRouting(providerRouting(t), in)
	if !reflect.DeepEqual(out.Renamed, map[string]string{"Auto": "Auto (Air)"}) {
		t.Fatalf("renamed %v", out.Renamed)
	}
	for _, g := range out.Groups {
		if g.Name == "Streaming" {
			t.Fatal("removed group came back")
		}
		if g.Name == "Proxy" && g.Proxies[0] != "Auto (Air)" {
			t.Fatalf("Proxy members %q", g.Proxies)
		}
	}
	if !slices.Contains(out.Rules, "DOMAIN-SUFFIX,netflix.com,Streaming") {
		t.Fatalf("rules %q", out.Rules) // the caller sends it to Via
	}
	rc := &node.ClashRouting{ProxyGroups: []map[string]any{{"name": "Auto", "type": "select", "proxies": []any{"HK 1"}}},
		Rules: []string{"DOMAIN,a.example,Auto,no-resolve", "IP-CIDR,1.0.0.0/8,Auto,no-resolve"}}
	out = SubscriptionRouting(rc, in)
	if want := []string{"DOMAIN,a.example,Auto (Air),no-resolve", "IP-CIDR,1.0.0.0/8,Auto (Air),no-resolve"}; !slices.Equal(out.Rules, want) {
		t.Fatalf("rules %q, want %q", out.Rules, want)
	}
}

// The new subscription fields keep through a save.
func TestSubscriptionRoutingFields(t *testing.T) {
	var p Profile
	if err := yaml.Unmarshal([]byte("subscriptions:\n  - {name: Air, url: 'https://a.example/s', rules_and_groups: true, skip_groups: [Ads]}\n"), &p); err != nil {
		t.Fatal(err)
	}
	s := p.Subscriptions[0]
	if !s.RulesAndGroups || !slices.Equal(s.SkipGroups, []string{"Ads"}) {
		t.Fatalf("%+v", s)
	}
}

// A provider group naming a group the person has (of the same name, or
// their copy of one it brings) keeps that member: theirs. Editing one
// provider group (a copy of it) leaves it in the others.
func TestSubscriptionRoutingYourGroupsAsMembers(t *testing.T) {
	in := routingInput(map[string]string{"HK 1": "HK 1"})
	mine := map[string]bool{"Proxy": true, "Auto": true}
	in.Yours = func(n string) bool { return mine[n] }
	rc := &node.ClashRouting{ProxyGroups: []map[string]any{
		{"name": "Proxy", "type": "select", "proxies": []any{"Auto", "HK 1"}},
		{"name": "Auto", "type": "url-test", "proxies": []any{"HK 1"}},
		{"name": "Streaming", "type": "select", "proxies": []any{"Proxy", "HK 1"}},
		{"name": "Only", "type": "select", "proxies": []any{"Proxy"}},
		{"name": "Pick", "type": "select", "proxies": []any{"Auto"}},
	}, Rules: []string{"DOMAIN,a.example,Only"}}
	out := SubscriptionRouting(rc, in)
	got := map[string][]string{}
	for _, g := range out.Groups {
		got[g.Name] = g.Proxies
	}
	want := map[string][]string{"Streaming": {"Proxy", "HK 1"}, "Only": {"Proxy"}, "Pick": {"Auto"}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("groups %v, want %v (skipped %+v)", got, want, out.Skipped)
	}
	if !slices.Equal(out.Rules, []string{"DOMAIN,a.example,Only"}) {
		t.Fatalf("rules %q", out.Rules)
	}
}

// A renamed group (another subscription has its name) keeps one name,
// whatever the order and content of the others: removing it, or editing
// it (a copy under that name), sticks, and its rules follow the copy.
func TestSubscriptionRoutingStableNames(t *testing.T) {
	rc := &node.ClashRouting{ProxyGroups: []map[string]any{
		{"name": "Auto", "type": "url-test", "proxies": []any{"HK 1"}},
		{"name": "Proxy", "type": "select", "proxies": []any{"Auto", "HK 1"}},
	}, Rules: []string{"DOMAIN,a.example,Auto"}}
	in := routingInput(map[string]string{"HK 1": "HK 1"})
	in.Others = func(n string) bool { return n == "Auto" || n == "Auto 2" }
	out := SubscriptionRouting(rc, in)
	if out.Renamed["Auto"] != "Auto (Air)" {
		t.Fatalf("renamed %v", out.Renamed)
	}

	// Removed under the name shown.
	in.Sub.SkipGroups = []string{"Auto (Air)"}
	out = SubscriptionRouting(rc, in)
	for _, g := range out.Groups {
		if g.Name == "Auto (Air)" || g.Name == "Proxy" && !slices.Equal(g.Proxies, []string{"HK 1"}) {
			t.Fatalf("removed group: %+v", out.Groups)
		}
	}

	// Edited: the person's copy is named "Auto (Air)". It stands for the
	// provider's group in members and rules; no "Auto (Air) 2" appears.
	in.Sub.SkipGroups = nil
	in.Yours = func(n string) bool { return n == "Auto (Air)" }
	out = SubscriptionRouting(rc, in)
	if len(out.Groups) != 1 || out.Groups[0].Name != "Proxy" || !slices.Equal(out.Groups[0].Proxies, []string{"Auto (Air)", "HK 1"}) {
		t.Fatalf("groups %+v", out.Groups)
	}
	if !slices.Equal(out.Rules, []string{"DOMAIN,a.example,Auto (Air)"}) {
		t.Fatalf("rules %q", out.Rules)
	}
	if !slices.ContainsFunc(out.Skipped, func(s ModuleSkip) bool { return s.Code == "group_name_taken" && s.Key == "Auto (Air)" }) {
		t.Fatalf("skipped %+v", out.Skipped)
	}
}

// A group's numbers stay within what the core takes and what is
// reasonable to run unasked.
func TestSubscriptionRoutingGroupLimits(t *testing.T) {
	rc := &node.ClashRouting{ProxyGroups: []map[string]any{
		{"name": "Fast", "type": "url-test", "proxies": []any{"HK 1"}, "tolerance": 70000, "interval": 1},
		{"name": "Safe", "type": "fallback", "proxies": []any{"HK 1"}, "timeout": 600000, "interval": 300},
		{"name": "Neg", "type": "fallback", "proxies": []any{"HK 1"}, "timeout": -5},
	}}
	out := SubscriptionRouting(rc, routingInput(map[string]string{"HK 1": "HK 1"}))
	g := map[string]Group{}
	for _, x := range out.Groups {
		g[x.Name] = x
	}
	if g["Fast"].Tolerance != 65535 || g["Fast"].Interval != "1m0s" {
		t.Errorf("Fast %+v", g["Fast"])
	}
	if g["Safe"].Timeout != 60000 || g["Safe"].Interval != "300s" {
		t.Errorf("Safe %+v", g["Safe"])
	}
	if g["Neg"].Timeout != 0 {
		t.Errorf("Neg %+v", g["Neg"])
	}
}

// Rule lists: only those the rules taken use, at a public address, at
// most hourly and MaxSubRuleSets of them; one another subscription
// brings under the same name is shared when it is the same list.
func TestSubscriptionRoutingRuleLists(t *testing.T) {
	providers := map[string]map[string]any{}
	add := func(name, u string, interval int) {
		providers[name] = map[string]any{"type": "http", "url": u, "interval": interval, "behavior": "domain"}
	}
	add("used", "https://lists.example.com/used.txt", 60)
	add("unused", "https://lists.example.com/unused.txt", 86400)
	add("lan", "http://192.168.1.1/list.txt", 86400)
	add("loop", "http://localhost:8080/list.txt", 86400)
	add("v6", "http://[fd00::1]/list.txt", 86400)
	add("shared", "https://lists.example.com/shared.txt", 86400)
	add("clash", "https://lists.example.com/clash.txt", 86400)
	rules := []string{"RULE-SET,used,DIRECT", "RULE-SET,lan,DIRECT", "RULE-SET,loop,DIRECT", "RULE-SET,v6,DIRECT", "RULE-SET,shared,DIRECT", "RULE-SET,clash,DIRECT"}
	in := routingInput(nil)
	in.OtherSet = func(n string) (RuleSet, bool) {
		switch n {
		case "shared":
			return RuleSet{Name: n, URL: "https://lists.example.com/shared.txt"}, true
		case "clash":
			return RuleSet{Name: n, URL: "https://other.example.com/clash.txt"}, true
		}
		return RuleSet{}, false
	}
	out := SubscriptionRouting(&node.ClashRouting{RuleProviders: providers, Rules: rules}, in)
	var names []string
	for _, rs := range out.RuleSets {
		names = append(names, rs.Name)
		if rs.Name == "used" && rs.Interval != "1h0m0s" {
			t.Errorf("interval %q", rs.Interval)
		}
	}
	if !slices.Equal(names, []string{"used", "shared"}) {
		t.Fatalf("lists %q", names)
	}
	if !slices.Equal(out.Rules, []string{"RULE-SET,used,DIRECT", "RULE-SET,shared,DIRECT"}) {
		t.Fatalf("rules %q", out.Rules)
	}
	codes := map[string]string{}
	for _, sk := range out.Skipped {
		if sk.Section == SectionRuleProviders {
			codes[sk.Key] = sk.Code
		}
	}
	want := map[string]string{"lan": "rule_provider_address", "loop": "rule_provider_address", "v6": "rule_provider_address", "clash": "rule_set_taken_sub"}
	if !reflect.DeepEqual(codes, want) {
		t.Fatalf("skipped %v", codes)
	}

	// At most MaxSubRuleSets lists: rules naming more are skipped.
	providers = map[string]map[string]any{}
	rules = nil
	for i := range MaxSubRuleSets + 3 {
		name := fmt.Sprintf("l%03d", i)
		add(name, "https://lists.example.com/"+name, 86400)
		rules = append(rules, "RULE-SET,"+name+",DIRECT")
	}
	out = SubscriptionRouting(&node.ClashRouting{RuleProviders: providers, Rules: rules}, routingInput(nil))
	if len(out.RuleSets) != MaxSubRuleSets || len(out.Rules) != MaxSubRuleSets {
		t.Fatalf("%d lists, %d rules", len(out.RuleSets), len(out.Rules))
	}
	n := 0
	for _, sk := range out.Skipped {
		if sk.Code == "too_many_rule_sets" {
			n++
		}
	}
	if n != 3 {
		t.Fatalf("skipped %+v", out.Skipped)
	}
}

func TestPublicListURL(t *testing.T) {
	for u, want := range map[string]bool{
		"https://cdn.jsdelivr.net/gh/x/list.txt": true,
		"http://203.0.113.7/list.txt":            true,
		"https://[2001:db8::1]/l":                true,
		"ftp://lists.example.com/l":              false,
		"file:///etc/passwd":                     false,
		"http://127.0.0.1:9090/l":                false,
		"http://10.0.0.1/l":                      false,
		"http://100.100.100.100/l":               false,
		"http://169.254.169.254/latest":          false,
		"http://[::1]/l":                         false,
		"http://[::ffff:127.0.0.1]/l":            false,
		"http://0.0.0.0/l":                       false,
		"http://localhost/l":                     false,
		"http://router/l":                        false,
		"http://nas.local/l":                     false,
		"http://printer.lan/l":                   false,
		"http://a.localhost/l":                   false,
		"http://2130706433/l":                    false,
		"http://0x7f.1/l":                        false,
		"https://cafe.de/l":                      true,
	} {
		if got := publicListURL(u); got != want {
			t.Errorf("publicListURL(%q) = %v", u, got)
		}
	}
}

func TestPublicAddr(t *testing.T) {
	for a, want := range map[string]bool{
		"1.1.1.1": true, "2606:4700::1111": true,
		"127.0.0.1": false, "10.1.2.3": false, "192.168.1.1": false, "172.16.0.1": false,
		"169.254.1.1": false, "100.64.0.1": false, "0.1.2.3": false, "192.0.0.8": false,
		"198.18.0.1": false, "224.0.0.1": false, "::1": false, "fe80::1": false, "fd00::1": false,
		"::ffff:127.0.0.1": false, "fec0::1": false,
		"64:ff9b::7f00:1": false, "64:ff9b::101:101": true, "64:ff9b:1::1": false,
		"2002:7f00:1::": false, "2002:c0a8:101::": false, "2002:101:101::": true,
		"2001:0:4136:e378::1": false,
	} {
		if got := PublicAddr(netip.MustParseAddr(a)); got != want {
			t.Errorf("PublicAddr(%s) = %v", a, got)
		}
	}
	for u, want := range map[string]bool{"https://[64:ff9b::7f00:1]/x": false, "https://[2002:7f00:1::]/x": false, "https://[fec0::1]/x": false} {
		if got := publicListURL(u); got != want {
			t.Errorf("publicListURL(%q) = %v", u, got)
		}
	}
}
