package daemon

import (
	"github.com/chenhg5/linker/internal/route"
	"testing"

	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/profile"
)

func TestChinaDirect(t *testing.T) {
	for rules, want := range map[string]bool{
		"GEOSITE,cn,DIRECT":                       true,
		"GEOIP,CN,DIRECT":                         true,
		"AND,((GEOSITE,cn),(NETWORK,tcp)),DIRECT": true,
		"GEOSITE,cn,Proxy":                        false,
		"GEOSITE,google,DIRECT":                   false,
	} {
		p := &profile.Profile{Rules: []string{rules, "MATCH,Proxy"}}
		if got := chinaDirect(p); got != want {
			t.Errorf("%s: %v, want %v", rules, got, want)
		}
	}
}

func TestFindBySource(t *testing.T) {
	conns := []core.Connection{
		{ID: "lan", SourceIP: "192.168.1.9", SourcePort: "5000"},
		{ID: "old", SourceIP: "127.0.0.1", SourcePort: "5000"},
		{ID: "new", SourceIP: "127.0.0.1", SourcePort: "5000"},
		{ID: "other", SourceIP: "::1", SourcePort: "6000"},
	}
	if c := findBySource(conns, 5000); c == nil || c.ID != "new" {
		t.Fatalf("5000: %+v", c)
	}
	if c := findBySource(conns, 6000); c == nil || c.ID != "other" {
		t.Fatalf("6000: %+v", c)
	}
	if c := findBySource(conns, 7000); c != nil {
		t.Fatalf("7000: %+v", c)
	}
}

func TestRuleLinesFinal(t *testing.T) {
	rules := []profile.Rule{
		{Type: profile.RuleGeoSite, Value: "cn", Policy: "DIRECT", Line: "GEOSITE,cn,DIRECT"},
		{Type: profile.RuleMatch, Policy: "Proxy", Line: "MATCH,Proxy"},
	}
	m := ruleLines([]string{"sniff", "rule_set=geosite-cn"}, []int{-1, 0}, rules, true)
	if m["rule_set=geosite-cn"] != "GEOSITE,cn,DIRECT" || m["final"] != "MATCH,Proxy" || m["sniff"] != "" {
		t.Fatalf("rule mode: %v", m)
	}
	if m := ruleLines(nil, nil, rules, false); m["final"] != "" {
		t.Fatalf("global mode: %v", m)
	}
}

// The differs hint: from the rule or the policy the rule names, and from
// the last line only through select groups.
func TestRouteDiffers(t *testing.T) {
	types := map[string]string{"Proxy": "select", "Inner": "select", "LB": "load-balance", "Smart": "smart", "Auto": "url-test", "FB": "fallback"}
	groupType := func(n string) string { return types[n] }
	ex := func(rule string, chain ...string) *route.Explanation {
		return &route.Explanation{Rule: rule, Policy: chain[0], Chain: chain, Node: chain[len(chain)-1]}
	}
	for _, c := range []struct {
		name      string
		rule      string
		chain     []string
		predicted *route.Explanation
		want      bool
	}{
		{"same", "MATCH,Proxy", []string{"Proxy", "hk"}, ex("MATCH,Proxy", "Proxy", "hk"), false},
		{"select, other line", "MATCH,Proxy", []string{"Proxy", "jp"}, ex("MATCH,Proxy", "Proxy", "hk"), true},
		{"nested selects, other line", "MATCH,Proxy", []string{"Proxy", "Inner", "jp"}, ex("MATCH,Proxy", "Proxy", "Inner", "hk"), true},
		{"load-balance: the chain ends at the group", "MATCH,LB", []string{"LB"}, ex("MATCH,LB", "LB", "hk"), false},
		{"load-balance: another member", "MATCH,LB", []string{"LB", "jp"}, ex("MATCH,LB", "LB", "hk"), false},
		{"smart picks per site", "MATCH,Smart", []string{"Smart", "jp"}, ex("MATCH,Smart", "Smart", "hk"), false},
		{"url-test moved", "MATCH,Auto", []string{"Auto", "jp"}, ex("MATCH,Auto", "Auto", "hk"), false},
		{"fallback moved", "MATCH,FB", []string{"FB", "jp"}, ex("MATCH,FB", "FB", "hk"), false},
		{"select over load-balance", "MATCH,Proxy", []string{"Proxy", "LB"}, ex("MATCH,Proxy", "Proxy", "LB", "hk"), false},
		{"select picks another group", "MATCH,Proxy", []string{"Proxy", "Smart", "jp"}, ex("MATCH,Proxy", "Proxy", "LB", "hk"), false},
		{"another rule", "DOMAIN-SUFFIX,example.com,LB", []string{"LB"}, ex("MATCH,LB", "LB", "hk"), true},
		{"rule spelled with spaces", "MATCH, Proxy", []string{"Proxy", "hk"}, ex("MATCH,Proxy", "Proxy", "hk"), false},
		{"another first policy", "MATCH,Smart", []string{"Proxy", "hk"}, ex("MATCH,Smart", "Smart", "hk"), true},
		{"rule not known: first policy decides", "", []string{"Auto", "jp"}, ex("MATCH,Smart", "Smart", "hk"), true},
		{"DIRECT", "GEOSITE,cn,DIRECT", []string{"DIRECT"}, ex("GEOSITE,cn,DIRECT", "DIRECT"), false},
		{"chain stops at a select group on explain's way", "MATCH,Proxy", []string{"Proxy", "Inner"}, ex("MATCH,Proxy", "Proxy", "Inner", "hk"), false},
		{"chain stops at another select group", "MATCH,Proxy", []string{"Proxy", "Inner"}, ex("MATCH,Proxy", "Proxy", "hk"), true},
	} {
		if got := routeDiffers(c.rule, c.chain, c.predicted, groupType); got != c.want {
			t.Errorf("%s: differs %v, want %v", c.name, got, c.want)
		}
	}
}
