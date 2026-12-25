package route

import (
	"net/netip"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/netinfo"
	"github.com/chenhg5/linker/internal/profile"
)

func TestAdditionalRuleExplanations(t *testing.T) {
	snapshot := netinfo.Snapshot{Interface: "en0", Type: "wifi", SSID: "Office", Gateway: netip.MustParseAddr("192.168.1.1"), Addrs: []netip.Prefix{netip.MustParsePrefix("192.168.1.22/24")}}
	cache := map[string][]netip.Prefix{"13335": {netip.MustParsePrefix("1.1.1.0/24"), netip.MustParsePrefix("2606:4700::/32")}}
	for _, tc := range []struct {
		cond string
		req  Request
		want string
	}{
		{"SRC-PORT,50000-51000", Request{SrcPort: 50500}, "match"}, {"SRC-PORT,50000", Request{SrcPort: 50001}, "no-match"}, {"SRC-PORT,50000", Request{}, "unknown"},
		{"PROTOCOL,HTTPS", Request{Protocol: "tls", Network: "tcp"}, "match"}, {"PROTOCOL,HTTPS", Request{Network: "tcp"}, "unknown"},
		{"PROTOCOL,HTTP", Request{Protocol: "http", Network: "tcp"}, "match"}, {"PROTOCOL,QUIC", Request{Protocol: "quic", Network: "udp"}, "match"},
		{"PROTOCOL,TCP", Request{Protocol: "tls", Network: "tcp"}, "match"}, {"PROTOCOL,UDP", Request{Protocol: "quic", Network: "udp"}, "match"},
		{"PROTOCOL,HTTPS", Request{Network: "udp"}, "no-match"},
		{"IP-ASN,13335", Request{Host: "1.1.1.1", ASNPrefixes: cache}, "match"},
		{"IP-ASN,13335", Request{Host: "2606:4700::1111", ASNPrefixes: cache}, "match"},
		{"IP-ASN,13335", Request{Host: "8.8.8.8", ASNPrefixes: cache}, "no-match"},
		{"IP-ASN,13335", Request{Host: "1.1.1.1"}, "unknown"},
		{"IP-ASN,13335", Request{Host: "a.example", IPs: []string{"1.1.1.1"}, ASNPrefixes: cache}, "match"},
		{"IP-ASN,13335,no-resolve", Request{Host: "a.example", IPs: []string{"1.1.1.1"}, ASNPrefixes: cache}, "no-match"},
		{"SUBNET,192.168.1.0/24", Request{NetworkSnapshot: &snapshot}, "match"},
		{"SUBNET,10.0.0.0/8", Request{NetworkSnapshot: &snapshot}, "no-match"},
		{"SUBNET,ROUTER:192.168.1.1", Request{NetworkSnapshot: &snapshot}, "match"},
		{"SUBNET,SSID:Office*", Request{NetworkSnapshot: &snapshot}, "match"},
		{"SUBNET,TYPE:WIFI", Request{NetworkSnapshot: &snapshot}, "match"},
		{"SUBNET,192.168.1.0/24", Request{}, "unknown"},
	} {
		fields := strings.Split(tc.cond, ",")
		line := fields[0] + "," + fields[1] + ",DIRECT"
		if len(fields) > 2 {
			line += "," + fields[2]
		}
		r, err := profile.ParseRule(line)
		if err != nil {
			t.Fatal(err)
		}
		got, _ := match(r, tc.req)
		if got != tc.want {
			t.Errorf("%s req=%+v: %s want %s", tc.cond, tc.req, got, tc.want)
		}
		not, _ := profile.ParseRule("NOT,((" + tc.cond + ")),DIRECT")
		got, _ = match(not, tc.req)
		want := map[string]string{"match": "no-match", "no-match": "match", "unknown": "unknown"}[tc.want]
		if got != want {
			t.Errorf("NOT %s: %s want %s", tc.cond, got, want)
		}
	}
}

func TestExplainNewInputsAndUnknownNetwork(t *testing.T) {
	r := resolved(t, "rules:\n  - AND,((SUBNET,SSID:Office),(PROTOCOL,TCP)),REJECT\n  - SRC-PORT,50000,DIRECT\n  - MATCH,DIRECT\n")
	ex, err := Explain(r, Request{Host: "example.com", SrcPort: 50000}, nil, true)
	if err != nil || len(ex.Uncertain) != 1 || !strings.Contains(ex.Uncertain[0].Note, "network") || ex.Rule != "SRC-PORT,50000,DIRECT" {
		t.Fatalf("%+v %v", ex, err)
	}
	for _, req := range []Request{{Host: "x", SrcPort: -1}, {Host: "x", SrcPort: 65536}, {Host: "x", Protocol: "garbage"}} {
		if _, err := Explain(r, req, nil, false); err == nil {
			t.Errorf("accepted invalid input %+v", req)
		}
	}
	r = resolved(t, "rules:\n  - PROTOCOL,UDP,REJECT\n  - MATCH,DIRECT\n")
	ex, err = Explain(r, Request{Host: "x", Protocol: "QUIC"}, nil, false)
	if err != nil || ex.Policy != "REJECT" {
		t.Fatalf("QUIC should imply UDP: %+v %v", ex, err)
	}
}
