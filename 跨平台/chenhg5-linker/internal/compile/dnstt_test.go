package compile

import (
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/profile"
)

const dnsttKey = "0123456789ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef"

func compileDNSTT(t *testing.T, y string, opt Options) (*Result, map[string]obj, map[string]obj) {
	t.Helper()
	p, err := profile.Parse([]byte(y))
	if err != nil {
		t.Fatal(err)
	}
	r, err := p.Resolve(nil)
	if err != nil {
		t.Fatal(err)
	}
	res, err := SingBox(r, opt)
	if err != nil {
		t.Fatal(err)
	}
	outs, servers := map[string]obj{}, map[string]obj{}
	for _, o := range res.Config["outbounds"].([]any) {
		outs[o.(obj)["tag"].(string)] = o.(obj)
	}
	for _, s := range res.Config["dns"].(obj)["servers"].([]any) {
		servers[s.(obj)["tag"].(string)] = s.(obj)
	}
	return res, outs, servers
}

func TestDNSTTLine(t *testing.T) {
	y := `
proxies:
  - {name: T, type: socks, server: 127.0.0.1, port: 1080, username: u, password: p, dnstt: {domain: t.example.com, public_key: ` + dnsttKey + `}}
  - {name: S, type: ssh, server: tunnel.internal, port: 22, username: u, password: p, dnstt: {domain: s.example.com, public_key: ` + dnsttKey + `, resolver: "https://dns.google/dns-query"}}
  - {name: U, type: shadowsocks, server: 127.0.0.1, port: 8388, method: aes-128-gcm, password: p, dnstt: {domain: u.example.com, public_key: ` + dnsttKey + `, resolver: "8.8.8.8"}}
groups:
  - {name: Proxy, type: select, proxies: [T, S, U]}
`
	_, outs, servers := compileDNSTT(t, y, Options{})
	line := outs["T"]
	if line["type"] != "socks" || line["detour"] != DNSTTTag("T") || line["server"] != "127.0.0.1" || line["server_port"] != 1080 {
		t.Fatalf("line %v", line)
	}
	tunnel := outs[DNSTTTag("T")]
	if tunnel["type"] != core.TypeDNSTT || tunnel["domain"] != "t.example.com" || tunnel["resolver"] != DNSTTResolverTag("T") ||
		tunnel["public_key"] != strings.ToLower(dnsttKey) {
		t.Fatalf("tunnel %v", tunnel)
	}
	if _, ok := tunnel["detour"]; ok {
		t.Fatal("the tunnel has a detour")
	}
	// The network's own resolver, by default.
	if s := servers[DNSTTResolverTag("T")]; s["type"] != "local" || s["detour"] != nil {
		t.Fatalf("resolver %v", s)
	}

	// A line's server name is never resolved: it goes as an address.
	if s := outs["S"]; s["server"] != "127.0.0.1" || s["detour"] != DNSTTTag("S") {
		t.Fatalf("ssh line %v", s)
	}
	// A DoH resolver by name: the name through the direct resolver, the
	// queries from here.
	if s := servers[DNSTTResolverTag("S")]; s["type"] != "https" || s["server"] != "dns.google" || s["domain_resolver"] != TagDNSDirect || s["detour"] != nil {
		t.Fatalf("doh resolver %v", s)
	}
	if s := servers[DNSTTResolverTag("U")]; s["type"] != "udp" || s["server"] != "8.8.8.8" || s["detour"] != nil {
		t.Fatalf("udp resolver %v", s)
	}
}

// Enhanced mode: the system's resolver points into the TUN, so "system"
// is the network's (DHCP) resolver, as for the direct resolver. Phones
// keep the system resolver: their VPN's own lookups stay out of it.
func TestDNSTTSystemResolverInEnhancedMode(t *testing.T) {
	y := `
tun: true
proxies:
  - {name: T, type: socks, server: 127.0.0.1, port: 1080, dnstt: {domain: t.example.com, public_key: ` + dnsttKey + `, resolver: system}}
groups:
  - {name: Proxy, type: select, proxies: [T]}
`
	_, _, servers := compileDNSTT(t, y, Options{TUNDNS: "127.0.0.1:53"})
	s := servers[DNSTTResolverTag("T")]
	if s["type"] != TypeDNSSystem {
		t.Fatalf("resolver %v", s)
	}
	if up := servers[s["upstream"].(string)]; up == nil || up["type"] == "local" {
		t.Fatalf("upstream %v", up)
	}
	_, _, servers = compileDNSTT(t, y, Options{Platform: PlatformIOS})
	if s := servers[DNSTTResolverTag("T")]; s["type"] != "local" {
		t.Fatalf("iOS resolver %v", s)
	}
}

func TestDNSTTRefused(t *testing.T) {
	base := `
proxies:
  - {name: T, type: socks, server: 127.0.0.1, port: 1080, dnstt: {domain: t.example.com, public_key: ` + dnsttKey + `}}
  - uri: "trojan://pw@hk.example.com:443#HK"
groups:
  - {name: Proxy, type: select, proxies: [T, HK]}
`
	for name, tc := range map[string]struct {
		y    string
		opt  Options
		warn string
	}{
		// A Helper that does not run the tunnel.
		"old helper": {base, Options{NoDNSTT: true}, "update it"},
		// The tunnel's queries never go through another line.
		"via": {base + "via:\n  T: HK\n", Options{}, "can't go through another line"},
	} {
		t.Run(name, func(t *testing.T) {
			res, outs, servers := compileDNSTT(t, tc.y, tc.opt)
			if outs["T"]["type"] != "block" {
				t.Fatalf("line %v", outs["T"])
			}
			if _, ok := outs[DNSTTTag("T")]; ok {
				t.Fatal("tunnel outbound left")
			}
			if _, ok := servers[DNSTTResolverTag("T")]; ok {
				t.Fatal("resolver left")
			}
			if !strings.Contains(strings.Join(res.Warnings, "\n"), tc.warn) {
				t.Fatalf("warnings %q", res.Warnings)
			}
		})
	}
}
