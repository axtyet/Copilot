package compile

import (
	"encoding/json"
	"reflect"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/node"
	"github.com/chenhg5/linker/internal/profile"
)

// A mieru line runs on Linker's mieru outbound, on every platform, with
// its settings as mieru takes them; a line through another (via) dials
// its server through it.
func TestMieruLine(t *testing.T) {
	y := `proxies:
  - {name: M, type: mieru, server: m.example.com, port: 8964, ports: ["2000:2010", "3000"], username: u, password: pw,
     mieru: {transport: udp, multiplexing: multiplexing_high, handshake_mode: HANDSHAKE_NO_WAIT, traffic_pattern: "CAcaBAgBEAI=", mtu: 1300}}
  - {name: T, type: mieru, server: 203.0.113.1, port: 443, username: u, password: pw}
  - {name: S, type: socks, server: 203.0.113.9, port: 1080}
via:
  T: S
groups:
  - {name: Proxy, type: select, proxies: [M, T]}
rules:
  - MATCH,Proxy
`
	for _, platform := range []string{"", PlatformAndroid} {
		m := build(t, y, Options{Platform: platform})
		got := map[string]map[string]any{}
		for _, o := range m["outbounds"].([]any) {
			o := o.(map[string]any)
			got[o["tag"].(string)] = o
		}
		want := map[string]any{"type": core.TypeMieru, "tag": "M", "server": "m.example.com", "server_port": float64(8964),
			"server_ports": []any{"2000-2010", "3000"}, "transport": "UDP", "username": "u", "password": "pw",
			"multiplexing": "MULTIPLEXING_HIGH", "handshake_mode": "HANDSHAKE_NO_WAIT", "traffic_pattern": "CAcaBAgBEAI=", "mtu": float64(1300)}
		mo := got["M"]
		for k := range mo {
			if _, ok := want[k]; !ok { // the dialer options every line has
				delete(mo, k)
			}
		}
		if !reflect.DeepEqual(mo, want) {
			t.Fatalf("%q: M %v\nwant %v", platform, mo, want)
		}
		if o := got["T"]; o["type"] != core.TypeMieru || o["transport"] != "TCP" || o["detour"] != "S" || o["multiplexing"] != nil {
			t.Fatalf("%q: T %v", platform, o)
		}
	}
}

// An older Linker Helper does not run mieru lines: they refuse
// connections, and a warning says to update the Helper.
func TestMieruOldHelper(t *testing.T) {
	y := `proxies:
  - {name: M, type: mieru, server: 203.0.113.1, port: 443, username: u, password: pw}
  - {name: S, type: socks, server: 203.0.113.9, port: 1080}
via:
  M: S
groups:
  - {name: Proxy, type: select, proxies: [M]}
rules:
  - MATCH,Proxy
`
	p, _ := profile.Parse([]byte(y))
	r, _ := p.Resolve(nil)
	res, err := SingBox(r, Options{NoMieru: true})
	if err != nil {
		t.Fatal(err)
	}
	for _, o := range res.Config["outbounds"].([]any) {
		if o := o.(obj); o["tag"] == "M" && o["type"] != "block" {
			t.Fatalf("mieru line for an old Helper: %v", o)
		}
	}
	if strings.Contains(string(res.JSON()), core.TypeMieru) {
		t.Fatal("linker-mieru in a config for an old Helper")
	}
	warned := false
	for _, w := range res.Warnings {
		warned = warned || (strings.Contains(w, `"M"`) && strings.Contains(w, "mieru"))
	}
	if !warned {
		t.Fatalf("warnings: %q", res.Warnings)
	}
}

// On iOS a line over mieru's UDP transport refuses connections, with a
// warning: its replay cache outgrows the Packet Tunnel's memory. TCP
// lines run as everywhere.
func TestMieruUDPOnIOS(t *testing.T) {
	y := `proxies:
  - {name: U, type: mieru, server: 203.0.113.1, port: 443, username: u, password: pw, mieru: {transport: UDP}}
  - {name: T, type: mieru, server: 203.0.113.1, port: 443, username: u, password: pw}
groups:
  - {name: Proxy, type: select, proxies: [U, T]}
rules:
  - MATCH,Proxy
`
	p, _ := profile.Parse([]byte(y))
	r, _ := p.Resolve(nil)
	for _, platform := range []string{"", PlatformAndroid, PlatformIOS} {
		res, err := SingBox(r, Options{Platform: platform})
		if err != nil {
			t.Fatal(err)
		}
		types := map[string]any{}
		for _, o := range res.Config["outbounds"].([]any) {
			o := o.(obj)
			types[o["tag"].(string)] = o["type"]
		}
		wantU := core.TypeMieru
		if platform == PlatformIOS {
			wantU = "block"
		}
		if types["U"] != wantU || types["T"] != core.TypeMieru {
			t.Fatalf("%q: U %v, T %v", platform, types["U"], types["T"])
		}
		warned := false
		for _, w := range res.Warnings {
			warned = warned || (strings.Contains(w, `"U"`) && strings.Contains(w, "iOS"))
		}
		if warned != (platform == PlatformIOS) {
			t.Fatalf("%q: warnings %q", platform, res.Warnings)
		}
	}
}

// An internationalized server goes to mieru in its ASCII form. A server
// mieru would refuse, or a transport it has not, blocks that line alone
// (Validate refuses both; this is for a profile that slips past it).
func TestMieruServerAndTransport(t *testing.T) {
	y := `proxies:
  - {name: IDN, type: mieru, server: сервер.рф, port: 1, username: u, password: pw}
  - {name: BAD, type: mieru, server: m.example.com, port: 1, username: u, password: pw}
  - {name: WS, type: mieru, server: m.example.com, port: 1, username: u, password: pw}
groups:
  - {name: Proxy, type: select, proxies: [IDN, BAD, WS]}
rules:
  - MATCH,Proxy
`
	p, err := profile.Parse([]byte(y))
	if err != nil {
		t.Fatal(err)
	}
	r, err := p.Resolve(nil)
	if err != nil {
		t.Fatal(err)
	}
	for i := range r.Nodes {
		switch r.Nodes[i].Name {
		case "BAD":
			r.Nodes[i].Server = "1.2.3.4.5"
		case "WS":
			r.Nodes[i].Transport = &node.Transport{Type: "ws", Path: "/x"}
		}
	}
	res, err := SingBox(r, Options{})
	if err != nil {
		t.Fatal(err)
	}
	var m map[string]any
	if err := json.Unmarshal(res.JSON(), &m); err != nil {
		t.Fatal(err)
	}
	got := map[string]map[string]any{}
	for _, o := range m["outbounds"].([]any) {
		o := o.(map[string]any)
		got[o["tag"].(string)] = o
	}
	if s := got["IDN"]["server"]; s != "xn--b1afb6bcb.xn--p1ai" {
		t.Errorf("IDN server %v", s)
	}
	if typ := got["BAD"]["type"]; typ != "block" {
		t.Errorf("BAD: %v", got["BAD"])
	}
	if !strings.Contains(strings.Join(res.Warnings, "\n"), `node "BAD": mieru server "1.2.3.4.5"`) {
		t.Errorf("warnings %q", res.Warnings)
	}
	if tr := got["WS"]["transport"]; tr != "TCP" {
		t.Errorf("WS transport %v", tr)
	}
}
