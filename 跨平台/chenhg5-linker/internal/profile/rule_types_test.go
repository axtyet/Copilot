package profile

import (
	"net/netip"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/netinfo"
)

func TestAdditionalRuleTypes(t *testing.T) {
	for _, tc := range []struct{ line, value string }{
		{"IP-ASN,AS0013335,DIRECT,no-resolve", "13335"},
		{"IP-ASN,4294967295,DIRECT", "4294967295"},
		{"SRC-PORT,50000-51000,DIRECT", "50000-51000"},
		{"SRC-PORT,65535,DIRECT", "65535"},
		{"PROTOCOL,HTTP,DIRECT", "http"}, {"PROTOCOL,HTTPS,DIRECT", "https"},
		{"PROTOCOL,TCP,DIRECT", "tcp"}, {"PROTOCOL,UDP,DIRECT", "udp"}, {"PROTOCOL,QUIC,DIRECT", "quic"},
		{"SUBNET,192.168.1.0/24,DIRECT", "192.168.1.0/24"},
		{"SUBNET,2001:db8::/32,DIRECT", "2001:db8::/32"},
		{"SUBNET,ROUTER:fe80::1,DIRECT", "ROUTER:fe80::1"},
		{"SUBNET,SSID:Office-*,DIRECT", "SSID:Office-*"},
		{"SUBNET,TYPE:WIRED,DIRECT", "TYPE:WIRED"},
	} {
		r, err := ParseRule(tc.line)
		if err != nil || r.Value != tc.value {
			t.Errorf("%s: %+v %v", tc.line, r, err)
		}
		typ, rest, _ := strings.Cut(tc.line, ",")
		val, tail, _ := strings.Cut(rest, ",")
		condition := typ + "," + val
		if strings.Contains(tail, "no-resolve") {
			condition += ",no-resolve"
		}
		for _, op := range []string{"AND", "OR", "NOT"} {
			if _, err := ParseRule(op + ",((" + condition + ")),DIRECT"); err != nil {
				t.Errorf("logical %s: %v", tc.line, err)
			}
		}
	}
	for _, line := range []string{
		"IP-ASN,0,DIRECT", "IP-ASN,-1,DIRECT", "IP-ASN,4294967296,DIRECT", "IP-ASN,abc,DIRECT",
		"SRC-PORT,0,DIRECT", "SRC-PORT,65536,DIRECT", "SRC-PORT,500-1,DIRECT", "PROTOCOL,garbage,DIRECT",
		"SUBNET,192.168.1.0/33,DIRECT", "SUBNET,ROUTER:aa:bb:cc:dd:ee:ff,DIRECT",
		"SUBNET,SSID:,DIRECT", "SUBNET,TYPE:CELLULAR,DIRECT", "SUBNET,BSSID:x,DIRECT",
	} {
		if _, err := ParseRule(line); err == nil {
			t.Errorf("accepted %s", line)
		}
	}
	for _, line := range []string{"USER-AGENT,Chrome,DIRECT", "NOT,((USER-AGENT,Chrome)),DIRECT"} {
		_, err := ParseRule(line)
		if err == nil || !strings.Contains(err.Error(), "MITM") || !strings.Contains(err.Error(), "IN-USER") {
			t.Errorf("missing actionable USER-AGENT error: %v", err)
		}
	}
}

func TestImplicitASNSubscriptions(t *testing.T) {
	p := &Profile{Rules: []string{"IP-ASN,13335,DIRECT", "NOT,((IP-ASN,AS13335)),DIRECT", "AND,((IP-ASN,15169),(PROTOCOL,TCP)),DIRECT"}}
	sets := p.DownloadRuleSets()
	if len(sets) != 2 || sets[0].Name != ASNRuleSetName("13335") || sets[1].Interval != "24h" || !strings.HasSuffix(sets[0].URL, "/asn/AS13335.json") {
		t.Fatalf("subscriptions %+v", sets)
	}
	if len(p.RuleSets) != 0 {
		t.Fatal("mutated profile")
	}
	p = Default()
	p.RuleSets = []RuleSet{{Name: ASNRuleSetName("13335"), URL: "https://example.com/x"}}
	if _, err := p.Resolve(nil); err == nil {
		t.Fatal("reserved ASN cache name accepted")
	}
}

func TestSubnetUsesSharedNetworkMatcher(t *testing.T) {
	snapshot := netinfo.Snapshot{Interface: "en0", Type: "wifi", SSID: "Office-北", Gateway: netip.MustParseAddr("192.168.1.1"), Addrs: []netip.Prefix{netip.MustParsePrefix("192.168.1.22/24"), netip.MustParsePrefix("2001:db8::1/64")}}
	for _, tc := range []struct {
		value string
		want  netinfo.Result
	}{
		{"192.168.1.0/24", netinfo.Match}, {"2001:db8::/32", netinfo.Match}, {"10.0.0.0/8", netinfo.NoMatch},
		{"ROUTER:192.168.1.1", netinfo.Match}, {"ROUTER:192.168.2.1", netinfo.NoMatch},
		{"SSID:Office-?", netinfo.Match}, {"SSID:office-*", netinfo.NoMatch},
		{"TYPE:WIFI", netinfo.Match}, {"TYPE:WIRED", netinfo.NoMatch},
	} {
		got, _ := EvalSubnet(tc.value, &snapshot)
		if got != tc.want {
			t.Errorf("%s: %v", tc.value, got)
		}
	}
	snapshot.SSID, snapshot.SSIDHidden = "", true
	if got, note := EvalSubnet("SSID:Office-*", &snapshot); got != netinfo.Unknown || !strings.Contains(note, "hidden") {
		t.Fatalf("hidden SSID: %v %s", got, note)
	}
	if got, _ := EvalSubnet("192.168.1.0/24", nil); got != netinfo.Unknown {
		t.Fatal("nil network must be unknown")
	}
}

func TestClashRetainsNewConditionsAndExplainsUserAgent(t *testing.T) {
	p, warns, err := FromClash([]byte(`proxy-groups:
  - {name: Proxy, type: select, proxies: [DIRECT]}
rules:
  - AND,((IP-ASN,AS13335),(SRC-PORT,50000),(PROTOCOL,HTTPS),(SUBNET,192.168.1.0/24)),DIRECT
  - USER-AGENT,Chrome,DIRECT
  - MATCH,DIRECT
`))
	if err != nil || len(p.Rules) != 2 || len(warns) != 1 || !strings.Contains(warns[0].Reason, "MITM") {
		t.Fatalf("Clash import %+v %+v %v", p, warns, err)
	}
	if _, err := p.Resolve(nil); err != nil {
		t.Fatal(err)
	}
}
