package compile

import (
	"encoding/json"
	"net/netip"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/netinfo"
	"github.com/chenhg5/linker/internal/profile"
)

func TestAdditionalRuleMappings(t *testing.T) {
	snapshot := netinfo.Snapshot{Interface: "en0", Addrs: []netip.Prefix{netip.MustParsePrefix("192.168.1.22/24")}, Gateway: netip.MustParseAddr("192.168.1.1"), Type: "wifi", SSID: "Office"}
	m := build(t, base+`rules:
  - SRC-PORT,50000,DIRECT
  - SRC-PORT,50001-51000,DIRECT
  - PROTOCOL,HTTP,DIRECT
  - PROTOCOL,HTTPS,DIRECT
  - PROTOCOL,TCP,DIRECT
  - PROTOCOL,UDP,DIRECT
  - PROTOCOL,QUIC,DIRECT
  - IP-ASN,13335,DIRECT
  - AND,((SUBNET,192.168.1.0/24),(NOT,((SRC-PORT,443))),(PROTOCOL,TCP)),DIRECT
  - NOT,((SUBNET,ROUTER:192.168.2.1)),DIRECT
  - MATCH,Proxy
`, Options{Network: &snapshot, RuleSetFiles: map[string]LocalRuleSet{profile.ASNRuleSetName("13335"): {Path: "/test/asn.json", Format: "source"}}})
	rs := rules(m)
	for _, tc := range []struct {
		i   int
		key string
		val any
	}{
		{2, "source_port", float64(50000)}, {3, "source_port_range", "50001:51000"}, {4, "protocol", "http"}, {5, "protocol", "tls"},
		{6, "network", "tcp"}, {7, "network", "udp"}, {8, "protocol", "quic"}, {9, "action", "resolve"}, {10, "rule_set", "asn-13335"},
	} {
		if rs[tc.i][tc.key] != tc.val {
			t.Errorf("rule %d %s: %v", tc.i, tc.key, rs[tc.i])
		}
	}
	sets := m["route"].(map[string]any)["rule_set"].([]any)
	if len(sets) != 1 || sets[0].(map[string]any)["type"] != "local" {
		t.Fatalf("sets %+v", sets)
	}
	// NOT of a constant false SUBNET becomes constant true.
	if rs[12]["invert"] != false {
		t.Fatalf("NOT SUBNET: %+v", rs[12])
	}
}

func TestMissingASNDisablesContainingRule(t *testing.T) {
	p, err := profile.Parse([]byte(base + `rules:
  - NOT,((IP-ASN,13335)),REJECT
  - OR,((IP-ASN,15169),(DOMAIN,example.com)),DIRECT
  - MATCH,Proxy
`))
	if err != nil {
		t.Fatal(err)
	}
	r, _ := p.Resolve(nil)
	res, err := SingBox(r, Options{})
	if err != nil {
		t.Fatal(err)
	}
	if len(res.Warnings) != 2 || strings.Contains(string(res.JSON()), `"invert"`) || strings.Contains(string(res.JSON()), `"rule_set"`) {
		t.Fatalf("missing ASN: %v %s", res.Warnings, res.JSON())
	}
}

func TestSubnetUnknownNetworkCompilesFalseWithWarning(t *testing.T) {
	for _, tc := range []struct {
		name, expression string
		snapshot         *netinfo.Snapshot
	}{
		{name: "no snapshot", expression: "SSID:Office"},
		{name: "hidden SSID", expression: "SSID:Office", snapshot: &netinfo.Snapshot{Interface: "en0", Type: "wifi", SSIDHidden: true}},
		{name: "unknown gateway", expression: "ROUTER:192.168.1.1", snapshot: &netinfo.Snapshot{Interface: "en0"}},
		{name: "missing addresses", expression: "192.168.1.0/24", snapshot: &netinfo.Snapshot{Interface: "en0"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			p, err := profile.Parse([]byte(base + "rules:\n  - SUBNET," + tc.expression + ",DIRECT\n  - NOT,((SUBNET," + tc.expression + ")),REJECT\n  - MATCH,Proxy\n"))
			if err != nil {
				t.Fatal(err)
			}
			r, err := p.Resolve(nil)
			if err != nil {
				t.Fatal(err)
			}
			res, err := SingBox(r, Options{Network: tc.snapshot})
			if err != nil {
				t.Fatalf("unknown network prevented compilation: %v", err)
			}
			if len(res.Warnings) != 2 {
				t.Fatalf("warnings: %v", res.Warnings)
			}
			for _, warning := range res.Warnings {
				if !strings.Contains(warning, "SUBNET "+tc.expression) || !strings.Contains(warning, "current network is unknown") || !strings.Contains(warning, "temporarily treated as no-match") {
					t.Fatalf("warning: %s", warning)
				}
			}
			rs := res.Config["route"].(obj)["rules"].([]any)
			if rs[2].(obj)["invert"] != true {
				t.Fatalf("unknown SUBNET must compile false: %v", rs[2])
			}
			if rs[3].(obj)["invert"] != false {
				t.Fatalf("NOT must invert the false condition: %v", rs[3])
			}
		})
	}
}

func TestASNFakeIPDNSMatching(t *testing.T) {
	m := build(t, "tun: true\n"+base+"rules:\n  - IP-ASN,13335,DIRECT\n  - IP-ASN,15169,Proxy,no-resolve\n  - MATCH,Proxy\n", Options{RuleSetFiles: map[string]LocalRuleSet{
		profile.ASNRuleSetName("13335"): {Path: "/test/asn.json", Format: "source"}, profile.ASNRuleSetName("15169"): {Path: "/test/asn2.json", Format: "source"},
	}})
	dns := m["dns"].(map[string]any)["rules"].([]any)
	n := 0
	for _, raw := range dns {
		r := raw.(map[string]any)
		if r["match_response"] == true {
			n++
			if r["rule_set"] != "asn-13335" {
				t.Fatalf("unexpected DNS match: %v", r)
			}
		}
	}
	if n != 1 {
		t.Fatalf("ASN DNS matches %d", n)
	}
}

func TestNestedASNKeepsRealDNSAnswersInFakeIPMode(t *testing.T) {
	m := build(t, "tun: true\n"+base+`rules:
  - NOT,((AND,((IP-ASN,13335),(PROTOCOL,TCP)))),Proxy
  - MATCH,Proxy
`, Options{RuleSetFiles: map[string]LocalRuleSet{profile.ASNRuleSetName("13335"): {Path: "/test/asn.json", Format: "source"}}})
	found := false
	for _, raw := range m["dns"].(map[string]any)["rules"].([]any) {
		r := raw.(map[string]any)
		if r["action"] == "respond" {
			found = true
			b, _ := json.Marshal(r)
			if !strings.Contains(string(b), "asn-13335") || strings.Contains(string(b), `"invert"`) || strings.Contains(string(b), `"network"`) {
				t.Fatalf("DNS should union positive IP leaves: %s", b)
			}
		}
	}
	if !found {
		t.Fatal("missing nested ASN DNS match")
	}
}
