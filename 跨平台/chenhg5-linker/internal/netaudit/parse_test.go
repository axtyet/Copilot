package netaudit

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestInterfaceAttributionIsInferred(t *testing.T) {
	xs := ParseInterfaces("utun2: flags=1\n inet 172.19.0.1 netmask 0xfffffffc\nutun4: flags=1\n inet6 fd7a:115c:a1e0::1 prefixlen 48\nutun9: flags=1\n inet6 fe80::1%utun9 prefixlen 64\n")
	if len(xs) != 3 || xs[0].Owner != "Linker" || xs[1].Owner != "Tailscale" || xs[2].Confidence != "unknown" {
		t.Fatal(xs)
	}
	for _, in := range xs {
		if in.Confidence == "confirmed" {
			t.Fatal("address pattern claimed process ownership")
		}
	}
}
func TestRoutesAndScopedDNS(t *testing.T) {
	rs := ParseRoutes("Routing tables\nInternet:\nDestination Gateway Flags Netif Expire\ndefault 192.168.0.1 UGSc en0\n128.0/1 link#17 UCS utun7\nInternet6:\nDestination Gateway Flags Netif Expire\n::/1 link#17 UCS utun7\n")
	if len(rs) != 3 || rs[1].Interface != "utun7" {
		t.Fatal(rs)
	}
	p, ok := ParsePrefix(rs[1].Destination)
	if !ok || p.String() != "128.0.0.0/1" {
		t.Fatal(p, ok)
	}
	ds := ParseResolvers("DNS configuration\nresolver #1\n nameserver[0] : 127.0.0.1\n flags : Request A records\nresolver #2\n domain : private.ts.net\n nameserver[0] : 100.100.100.100\n if_index : 12 (utun4)\n flags : Supplemental, Request A records\nDNS configuration (for scoped queries)\nresolver #1\n nameserver[0] : 100.100.100.100\n if_index : 12 (utun4)\n flags : Scoped, Request A records\n")
	if len(ds) != 3 || ds[0].Scope != "global" || ds[1].Scope != "supplemental" || ds[2].Scope != "interface" || ds[1].Interface != "utun4" {
		t.Fatal(ds)
	}
}
func TestMultipleTunnelsNotAConflict(t *testing.T) {
	r := Report{Snapshot: Snapshot{Interfaces: []Interface{{Name: "utun1"}, {Name: "utun2"}}}}
	Analyze(&r)
	if len(r.Findings) != 1 || r.Findings[0].Severity != "info" {
		t.Fatal(r.Findings)
	}
}
func TestDNSMismatchAndDefaultsAreWarnings(t *testing.T) {
	r := Report{Snapshot: Snapshot{Routes: []Route{{Family: "ipv4", Destination: "0/1", Interface: "utun1"}, {Family: "ipv4", Destination: "default", Interface: "utun2"}}, Resolvers: []Resolver{{Servers: []string{"100.100.100.100"}, Interface: "utun2"}}}, Lookups: []Lookup{{Target: "100.100.100.100", Interface: "utun1"}}}
	Analyze(&r)
	ids := map[string]bool{}
	for _, f := range r.Findings {
		ids[f.ID] = true
	}
	if !ids["multiple_tunnel_defaults"] || !ids["tailscale_dns_route"] {
		t.Fatal(r.Findings)
	}
}
func TestRedactionIsDeepAndComplete(t *testing.T) {
	ip, domain, service := "192.168.42.77", "secret.ts.net", "Private office"
	snap := Snapshot{Interfaces: []Interface{{Name: "utun1", Addresses: []string{ip}}}, Routes: []Route{{Destination: "192.168.42/24", Gateway: ip, Interface: "utun1"}}, Resolvers: []Resolver{{Domain: domain, Servers: []string{ip}}}}
	r := Report{Snapshot: snap, Services: []ServiceDNS{{Service: service, Servers: []string{ip}}}, Port53: []string{"private-process " + ip}, Lookups: []Lookup{{Target: ip}}, Findings: []Finding{{Evidence: []string{ip}}}, Changes: &Changes{DNS: &DNSChanges{Services: map[string]*DNSEntry{service: {Before: []string{ip}, Installed: []string{ip}, Error: domain}}}, Session: &Session{Before: snap, Active: &snap, After: &snap, Residuals: []Finding{{Evidence: []string{ip}}}}}}
	out := Redact(r)
	b, _ := json.Marshal(out)
	for _, private := range []string{ip, domain, service, "192.168.42"} {
		if strings.Contains(string(b), private) {
			t.Fatalf("private value remained: %s", private)
		}
	}
	if r.Snapshot.Interfaces[0].Addresses[0] != ip || r.Changes.DNS.Services[service].Before[0] != ip {
		t.Fatal("redaction mutated input")
	}
	if got := mask("fd7a:115c:a1e0::/48"); got != "IPv6/48" {
		t.Fatal(got)
	}
}

func TestDefaultRoutesInDifferentFamiliesNotCompeting(t *testing.T) {
	r := Report{Snapshot: Snapshot{Routes: []Route{{Family: "ipv4", Destination: "default", Interface: "utun1"}, {Family: "ipv6", Destination: "default", Interface: "utun2"}}}}
	Analyze(&r)
	for _, f := range r.Findings {
		if f.ID == "multiple_tunnel_defaults" {
			t.Fatal("IPv4 and IPv6 treated as competing default routes")
		}
	}
}
