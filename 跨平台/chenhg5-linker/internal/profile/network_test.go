package profile

import (
	"net/netip"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/netinfo"
)

const policyBase = `mode: rule
listen: 127.0.0.1:7890
proxies:
  - {name: hk, type: socks, server: 10.0.0.1, port: 1080}
  - {name: jp, type: socks, server: 10.0.0.2, port: 1080}
groups:
  - {name: Proxy, type: select, proxies: [hk, jp]}
  - {name: Auto, type: url-test, proxies: [hk, jp]}
rules:
  - MATCH,Proxy
`

func TestNetworkPolicies(t *testing.T) {
	p, err := Parse([]byte(policyBase + `network_policies:
  - name: Home
    match: {router: ["A4-2B-B0-1-2-3"], ssid: ["Home*"]}
    mode: direct
  - name: Office
    match: {cidr: [10.20.0.0/16], gateway: [10.20.0.1], type: [ethernet]}
    select: {Proxy: jp}
`))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := p.Resolve(nil); err != nil {
		t.Fatal(err)
	}
	office := p.NetworkPolicies[1].Match
	if len(office.CIDR) != 1 || office.CIDR[0] != netip.MustParsePrefix("10.20.0.0/16") || office.Gateway[0] != netip.MustParseAddr("10.20.0.1") {
		t.Fatalf("office match = %+v", office)
	}
	home := netinfo.Snapshot{Interface: "en0", Type: netinfo.TypeWiFi, Gateway: netip.MustParseAddr("192.168.1.1"), RouterMAC: "a4:2b:b0:01:02:03", SSIDHidden: true}
	if pol := p.PolicyFor(home); pol == nil || pol.Name != "Home" {
		t.Fatalf("home -> %+v", pol)
	}
	work := netinfo.Snapshot{Interface: "en4", Type: netinfo.TypeEthernet, Addrs: []netip.Prefix{netip.MustParsePrefix("10.20.3.4/16")}, Gateway: netip.MustParseAddr("10.20.0.1")}
	if pol := p.PolicyFor(work); pol == nil || pol.Name != "Office" {
		t.Fatalf("office -> %+v", pol)
	}
	// Only the hidden Wi-Fi name could match: that is not a match.
	cafe := netinfo.Snapshot{Interface: "en0", Type: netinfo.TypeWiFi, Gateway: netip.MustParseAddr("172.16.0.1"), RouterMAC: "00:11:22:33:44:55", SSIDHidden: true}
	if pol := p.PolicyFor(cafe); pol != nil {
		t.Fatalf("cafe -> %+v", pol)
	}
	// Saving keeps the policies readable.
	b, err := p.Marshal()
	if err != nil || !strings.Contains(string(b), "10.20.0.0/16") || !strings.Contains(string(b), "network_policies") {
		t.Fatalf("marshal: %v\n%s", err, b)
	}
}

func TestNetworkPolicyErrors(t *testing.T) {
	for _, c := range []struct{ yaml, want string }{
		{"  - {match: {type: [wifi]}, mode: direct}", "needs a name"},
		{"  - {name: A, mode: direct}", "match needs"},
		{"  - {name: A, match: {router: [nope]}, mode: direct}", "not a MAC"},
		{"  - {name: A, match: {type: [wifi]}}", "set mode, select or hosts"},
		{"  - {name: A, match: {type: [wifi]}, mode: fast}", `mode "fast"`},
		{"  - {name: A, match: {type: [wifi]}, select: {Nope: hk}}", `no group "Nope"`},
		{"  - {name: A, match: {type: [wifi]}, select: {Auto: hk}}", "only select groups"},
		{"  - {name: A, match: {type: [wifi]}, select: {Proxy: Auto}}", `no member "Auto"`},
		{"  - {name: A, match: {type: [wifi]}, mode: direct}\n  - {name: A, match: {type: [ethernet]}, mode: direct}", "name used twice"},
		{"  - {name: A, match: {type: [wifi]}, hosts: {\"bad name!\": [10.0.0.1]}}", `network policy "A": hosts "bad name!": want a domain`},
		{"  - {name: A, match: {type: [wifi]}, hosts: {nas.lan: []}}", `hosts "nas.lan": no address`},
		{"  - {name: A, match: {type: [wifi]}, hosts: {nas.lan: [10.0.0.1, other.lan]}}", "IP addresses or to one domain"},
	} {
		p, err := Parse([]byte(policyBase + "network_policies:\n" + c.yaml + "\n"))
		if err == nil {
			_, err = p.Resolve(nil)
		}
		if err == nil || !strings.Contains(err.Error(), c.want) {
			t.Errorf("%s: err %v, want %q", c.yaml, err, c.want)
		}
	}
}

// A policy may set only DNS hosts (#607): exact names, *.domain and
// +.domain, written like dns.hosts and normalized the same way; laid over
// dns.hosts, a name in both answers with the policy's.
func TestNetworkPolicyHosts(t *testing.T) {
	p, err := Parse([]byte(policyBase + `dns:
  hosts:
    bi.example.com: [203.0.113.9]
    keep.example.com: [203.0.113.10]
network_policies:
  - name: Office
    match: {cidr: [192.168.68.0/24]}
    hosts:
      BI.Example.com.: [" 192.168.68.33 "]
      +.internal.example.com: [192.168.68.33]
`))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := p.Resolve(nil); err != nil {
		t.Fatal(err)
	}
	pol := &p.NetworkPolicies[0]
	if v := pol.Hosts["bi.example.com"]; len(v) != 1 || v[0] != "192.168.68.33" {
		t.Fatalf("not normalized: %v", pol.Hosts)
	}
	got := pol.WithHosts(p.DNS.Hosts)
	if got["bi.example.com"][0] != "192.168.68.33" || got["keep.example.com"][0] != "203.0.113.10" || got["+.internal.example.com"][0] != "192.168.68.33" {
		t.Fatalf("merged: %v", got)
	}
	if p.DNS.Hosts["bi.example.com"][0] != "203.0.113.9" {
		t.Fatalf("dns.hosts changed: %v", p.DNS.Hosts)
	}
	var none *NetworkPolicy
	if g := none.WithHosts(p.DNS.Hosts); len(g) != 2 {
		t.Fatalf("no policy: %v", g)
	}
	b, err := p.Marshal()
	if err != nil || !strings.Contains(string(b), "+.internal.example.com") {
		t.Fatalf("marshal: %v\n%s", err, b)
	}
}
