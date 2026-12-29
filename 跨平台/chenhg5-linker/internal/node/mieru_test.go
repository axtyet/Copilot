//go:build with_mieru

package node

import (
	"encoding/base64"
	"reflect"
	"strings"
	"testing"

	mierutp "github.com/enfein/mieru/v3/apis/trafficpattern"
	"github.com/enfein/mieru/v3/pkg/appctl"
	mierupb "github.com/enfein/mieru/v3/pkg/appctl/appctlpb"
	"google.golang.org/protobuf/proto"
	"gopkg.in/yaml.v3"
)

var testPattern = mierutp.Encode(&mierupb.TrafficPattern{Seed: proto.Int32(7), TcpFragment: &mierupb.TCPFragment{Enable: proto.Bool(true), MaxSleepMs: proto.Int32(2)}})

func TestMieruFromClash(t *testing.T) {
	for _, tc := range []struct {
		name, yaml string
		want       Node
	}{
		{"port", `{name: M1, type: mieru, server: 1.2.3.4, port: 2999, transport: TCP, udp: true, username: u, password: p, multiplexing: MULTIPLEXING_LOW}`,
			Node{Name: "M1", Type: TypeMieru, Server: "1.2.3.4", Port: 2999, Username: "u", Password: "p", Mieru: &Mieru{Multiplexing: "MULTIPLEXING_LOW"}}},
		{"port-range UDP", `{name: M2, type: mieru, server: m.example.com, port-range: 2090-2099, transport: UDP, username: u, password: p, handshake-mode: HANDSHAKE_NO_WAIT, traffic-pattern: "` + testPattern + `"}`,
			Node{Name: "M2", Type: TypeMieru, Server: "m.example.com", Port: 2090, Ports: []string{"2090-2099"}, Username: "u", Password: "p",
				Mieru: &Mieru{Transport: "UDP", HandshakeMode: "HANDSHAKE_NO_WAIT", TrafficPattern: testPattern}}},
		{"defaults", `{name: M3, type: mieru, server: 1.2.3.4, port: 1, transport: tcp, username: u, password: p}`,
			Node{Name: "M3", Type: TypeMieru, Server: "1.2.3.4", Port: 1, Username: "u", Password: "p"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var p ClashProxy
			if err := yaml.Unmarshal([]byte(tc.yaml), &p); err != nil {
				t.Fatal(err)
			}
			n, err := FromClash(p)
			if err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(*n, tc.want) {
				t.Fatalf("got  %+v %+v\nwant %+v %+v", *n, n.Mieru, tc.want, tc.want.Mieru)
			}
			// And back: what Linker writes, Linker (and mihomo) reads.
			c, err := ToClash(*n)
			if err != nil {
				t.Fatal(err)
			}
			if c["type"] != "mieru" || c["udp"] != true {
				t.Fatalf("clash %v", c)
			}
			if len(n.Ports) > 0 && (c["port-range"] != n.Ports[0] || c["port"] != nil) {
				t.Fatalf("clash %v: mihomo takes a port or a range, not both", c)
			}
			back, err := FromClash(ClashProxy(c))
			if err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(*back, *n) {
				t.Fatalf("round trip %+v, want %+v", *back, *n)
			}
		})
	}
	for name, y := range map[string]string{
		"no password":  `{name: X, type: mieru, server: 1.2.3.4, port: 1, username: u}`,
		"transport":    `{name: X, type: mieru, server: 1.2.3.4, port: 1, username: u, password: p, transport: QUIC}`,
		"multiplexing": `{name: X, type: mieru, server: 1.2.3.4, port: 1, username: u, password: p, multiplexing: MAX}`,
		"pattern":      `{name: X, type: mieru, server: 1.2.3.4, port: 1, username: u, password: p, traffic-pattern: "not base64!"}`,
		"range":        `{name: X, type: mieru, server: 1.2.3.4, port-range: 9-1, username: u, password: p}`,
	} {
		var p ClashProxy
		_ = yaml.Unmarshal([]byte(y), &p)
		if _, err := FromClash(p); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
}

func TestMierusLink(t *testing.T) {
	link := "mierus://alice:p%40ss@m.example.com?profile=Home&mtu=1300&multiplexing=MULTIPLEXING_HIGH&handshake-mode=HANDSHAKE_NO_WAIT" +
		"&traffic-pattern=" + strings.ReplaceAll(testPattern, "+", "%2B") + "&port=8964&protocol=UDP&port=2000-2010&protocol=UDP"
	n, err := ParseURI(link)
	if err != nil {
		t.Fatal(err)
	}
	want := Node{Name: "Home", Type: TypeMieru, Server: "m.example.com", Port: 8964, Ports: []string{"2000-2010"}, Username: "alice", Password: "p@ss",
		Mieru: &Mieru{Transport: "UDP", Multiplexing: "MULTIPLEXING_HIGH", HandshakeMode: "HANDSHAKE_NO_WAIT", TrafficPattern: testPattern, MTU: 1300}}
	if !reflect.DeepEqual(*n, want) {
		t.Fatalf("got  %+v %+v\nwant %+v %+v", *n, n.Mieru, want, want.Mieru)
	}

	// Linker's link is mieru's: mieru reads it, and Linker reads it back.
	out, warns, err := ShareURI(*n)
	if err != nil || len(warns) > 0 {
		t.Fatal(err, warns)
	}
	if !strings.HasPrefix(out, "mierus://") {
		t.Fatalf("share link %s", out)
	}
	p, err := appctl.URLToClientProfile(out)
	if err != nil {
		t.Fatalf("mieru refuses Linker's link: %v", err)
	}
	if p.GetUser().GetPassword() != "p@ss" || p.GetProfileName() != "Home" || p.GetMtu() != 1300 ||
		len(p.GetServers()[0].GetPortBindings()) != 2 || p.GetServers()[0].GetPortBindings()[1].GetPortRange() != "2000-2010" {
		t.Fatalf("mieru read %v", p)
	}
	back, err := ParseURI(out)
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(*back, *n) {
		t.Fatalf("round trip %+v, want %+v", *back, *n)
	}

	// mieru's own links, as `mieru export config --simple` writes them.
	urls, err := appctl.ClientProfileToMultiURLs(&mierupb.ClientProfile{
		ProfileName: proto.String("Office"), User: &mierupb.User{Name: proto.String("bob"), Password: proto.String("pw")},
		Servers: []*mierupb.ServerEndpoint{
			{IpAddress: proto.String("2001:db8::1"), PortBindings: []*mierupb.PortBinding{{Port: proto.Int32(443), Protocol: mierupb.TransportProtocol_TCP.Enum()}}},
		},
		Multiplexing: &mierupb.MultiplexingConfig{Level: mierupb.MultiplexingLevel_MULTIPLEXING_OFF.Enum()},
	})
	if err != nil {
		t.Fatal(err)
	}
	m, err := ParseURI(urls[0])
	if err != nil {
		t.Fatal(err)
	}
	if m.Name != "Office" || m.Server != "2001:db8::1" || m.Port != 443 || m.Mieru == nil || m.Mieru.Multiplexing != "MULTIPLEXING_OFF" || m.Mieru.Transport != "" {
		t.Fatalf("mieru's link: %+v %+v", *m, m.Mieru)
	}
	if out, _, _ := ShareURI(*m); !strings.Contains(out, "@[2001:db8::1]?") {
		t.Fatalf("IPv6 server in %s", out)
	}

	for name, bad := range map[string]string{
		"no password":   "mierus://alice@h?profile=x&port=1&protocol=TCP",
		"no port":       "mierus://alice:p@h?profile=x",
		"unpaired port": "mierus://alice:p@h?profile=x&port=1&port=2&protocol=TCP",
		"bad protocol":  "mierus://alice:p@h?profile=x&port=1&protocol=QUIC",
		"bad server":    "mierus://alice:p@1.2.3.4.5?profile=x&port=1&protocol=TCP",
		"bad mtu":       "mierus://alice:p@h?profile=x&port=1&protocol=TCP&mtu=9000",
	} {
		if _, err := ParseURI(bad); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
}

// mieru's full link (mieru export config) holds a whole configuration:
// each profile, server and transport becomes a line.
func TestMieruConfigLink(t *testing.T) {
	cfg := &mierupb.ClientConfig{
		Profiles: []*mierupb.ClientProfile{
			{ProfileName: proto.String("Home"), User: &mierupb.User{Name: proto.String("u"), Password: proto.String("p")},
				Servers: []*mierupb.ServerEndpoint{{DomainName: proto.String("h.example.com"), PortBindings: []*mierupb.PortBinding{
					{Port: proto.Int32(8964), Protocol: mierupb.TransportProtocol_TCP.Enum()},
					{PortRange: proto.String("2000-2010"), Protocol: mierupb.TransportProtocol_TCP.Enum()},
				}}}},
			{ProfileName: proto.String("Work"), User: &mierupb.User{Name: proto.String("w"), Password: proto.String("q")},
				Multiplexing: &mierupb.MultiplexingConfig{Level: mierupb.MultiplexingLevel_MULTIPLEXING_HIGH.Enum()},
				Servers: []*mierupb.ServerEndpoint{{IpAddress: proto.String("1.2.3.4"), PortBindings: []*mierupb.PortBinding{
					{Port: proto.Int32(1000), Protocol: mierupb.TransportProtocol_TCP.Enum()},
					{Port: proto.Int32(1001), Protocol: mierupb.TransportProtocol_UDP.Enum()},
				}}}},
		},
		ActiveProfile: proto.String("Home"),
		Socks5Port:    proto.Int32(1080),
	}
	link, err := appctl.ClientConfigToURL(cfg)
	if err != nil {
		t.Fatal(err)
	}
	ns, err := ParseMieruConfig(link)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, n := range ns {
		names = append(names, n.Name)
	}
	if want := []string{"Home", "Work 1.2.3.4:1000 TCP", "Work 1.2.3.4:1001 UDP"}; !reflect.DeepEqual(names, want) {
		t.Fatalf("names %q, want %q", names, want)
	}
	if h := ns[0]; h.Port != 8964 || !reflect.DeepEqual(h.Ports, []string{"2000-2010"}) || h.Server != "h.example.com" || h.Mieru != nil {
		t.Fatalf("Home %+v %+v", h, h.Mieru)
	}
	if w := ns[2]; w.Mieru == nil || w.Mieru.Transport != "UDP" || w.Mieru.Multiplexing != "MULTIPLEXING_HIGH" || w.Password != "q" {
		t.Fatalf("Work UDP %+v %+v", w, w.Mieru)
	}
	// One link gives its first line; a subscription gives them all.
	if n, err := ParseURI(link); err != nil || n.Name != "Home" {
		t.Fatalf("ParseURI: %v %v", n, err)
	}
	res, err := ParseSubscription([]byte(link + "\n" + "mierus://a:b@c?profile=Other&port=1&protocol=TCP\n"))
	if err != nil {
		t.Fatal(err)
	}
	if len(res.Nodes) != 4 || res.Nodes[3].Name != "Other" {
		t.Fatalf("subscription %d lines", len(res.Nodes))
	}

	// A password kept only as its hash cannot connect: say so.
	cfg.Profiles[0].User = &mierupb.User{Name: proto.String("u"), HashedPassword: proto.String("abcd")}
	link, _ = appctl.ClientConfigToURL(cfg)
	if _, err := ParseMieruConfig(link); err == nil || !strings.Contains(err.Error(), "hash") {
		t.Fatalf("hashed password: %v", err)
	}
	for _, bad := range []string{"mieru://!!!", "mieru://" + base64.StdEncoding.EncodeToString([]byte("not protobuf at all")), "mieru://"} {
		if _, err := ParseMieruConfig(bad); err == nil {
			t.Errorf("%q accepted", bad)
		}
	}
}

// Linker's own mieru outbound and the one forks of sing-box have.
func TestMieruFromSingBox(t *testing.T) {
	for _, typ := range []string{"linker-mieru", "mieru"} {
		res, err := ParseSubscription([]byte(`{"outbounds": [{"type": "` + typ + `", "tag": "M", "server": "1.2.3.4", "server_ports": ["2000:2010"],
			"transport": "UDP", "username": "u", "password": "p", "multiplexing": "MULTIPLEXING_LOW", "mtu": 1400}]}`))
		if err != nil {
			t.Fatal(err)
		}
		if len(res.Nodes) != 1 {
			t.Fatalf("%s: %d lines, skipped %v", typ, len(res.Nodes), res.Skipped)
		}
		n := res.Nodes[0]
		want := Node{Name: "M", Type: TypeMieru, Server: "1.2.3.4", Port: 2000, Ports: []string{"2000-2010"}, Username: "u", Password: "p",
			Mieru: &Mieru{Transport: "UDP", Multiplexing: "MULTIPLEXING_LOW", MTU: 1400}}
		if !reflect.DeepEqual(n, want) {
			t.Fatalf("%s: got %+v %+v", typ, n, n.Mieru)
		}
	}
}

func TestMieruSecrets(t *testing.T) {
	n := Node{Name: "M", Type: TypeMieru, Server: "1.2.3.4", Port: 1, Username: "u", Password: "hunter2"}
	if r := n.Redacted(); r.Password == "hunter2" {
		t.Fatal("password shown")
	}
	if !reflect.DeepEqual(n.Secrets(), []string{"hunter2"}) {
		t.Fatalf("secrets %v", n.Secrets())
	}
	if p := n.WithPlaceholders(); p.Password == "hunter2" || p.Password == "" {
		t.Fatalf("placeholder %q", p.Password)
	}
}

// mieru's documented simple link has ports over TCP and over UDP: Linker
// makes a line of each (a line has one transport). A single link takes
// the first, TCP; a subscription or pasted list takes both.
func TestMierusLinkBothTransports(t *testing.T) {
	link := "mierus://baozi:manlianpenfen@1.2.3.4?handshake-mode=HANDSHAKE_NO_WAIT&mtu=1400&multiplexing=MULTIPLEXING_HIGH" +
		"&port=6666&port=9998-9999&port=6489&port=4896-4897&profile=default&protocol=TCP&protocol=TCP&protocol=UDP&protocol=UDP"
	ns, err := ParseMierus(link)
	if err != nil {
		t.Fatal(err)
	}
	want := []Node{
		{Name: "default TCP", Type: TypeMieru, Server: "1.2.3.4", Port: 6666, Ports: []string{"9998-9999"}, Username: "baozi", Password: "manlianpenfen",
			Mieru: &Mieru{Multiplexing: "MULTIPLEXING_HIGH", HandshakeMode: "HANDSHAKE_NO_WAIT", MTU: 1400}},
		{Name: "default UDP", Type: TypeMieru, Server: "1.2.3.4", Port: 6489, Ports: []string{"4896-4897"}, Username: "baozi", Password: "manlianpenfen",
			Mieru: &Mieru{Transport: "UDP", Multiplexing: "MULTIPLEXING_HIGH", HandshakeMode: "HANDSHAKE_NO_WAIT", MTU: 1400}},
	}
	if !reflect.DeepEqual(ns, want) {
		t.Fatalf("got  %+v\nwant %+v", ns, want)
	}
	n, err := ParseURI(link)
	if err != nil || !reflect.DeepEqual(*n, want[0]) {
		t.Fatalf("one link: %+v, %v", n, err)
	}
	res, err := ParseSubscription([]byte(link + "\n"))
	if err != nil || len(res.Skipped) > 0 || !reflect.DeepEqual(res.Nodes, want) {
		t.Fatalf("list: %+v, %v", res, err)
	}
	// Without a profile name, each is named by its server and port.
	ns, err = ParseMierus("mierus://u:p@h.example?port=1&protocol=TCP&port=2&protocol=UDP")
	if err != nil || ns[0].Name != "h.example:1 TCP" || ns[1].Name != "h.example:2 UDP" {
		t.Fatalf("unnamed: %+v, %v", ns, err)
	}
}

// mieru takes an IP address or an ASCII domain name, and refuses the
// core's whole configuration for anything else: Linker checks it first,
// and turns an internationalized name into its punycode form.
func TestMieruServer(t *testing.T) {
	for in, want := range map[string]string{
		"m.example.com":  "m.example.com",
		"m.example.com.": "m.example.com",
		"203.0.113.1":    "203.0.113.1",
		"2001:db8::1":    "2001:db8::1",
		"сервер.рф":      "xn--b1afb6bcb.xn--p1ai",
		"Ünï.example":    "xn--n-nga1b.example",
		"_srv.example":   "_srv.example",
	} {
		if got, err := MieruServer(in); err != nil || got != want {
			t.Errorf("MieruServer(%q) = %q, %v; want %q", in, got, err, want)
		}
	}
	for _, bad := range []string{"", "1.2.3.4.5", "fe80::1%en0", "a b.example", "-a.example", "a..example", "a/b.example", strings.Repeat("a", 64) + ".example"} {
		if got, err := MieruServer(bad); err == nil {
			t.Errorf("MieruServer(%q) = %q, accepted", bad, got)
		}
		n := Node{Name: "M", Type: TypeMieru, Server: bad, Port: 1, Username: "u", Password: "p"}
		if bad != "" && n.Validate() == nil {
			t.Errorf("Validate accepted server %q", bad)
		}
	}
	n := Node{Name: "M", Type: TypeMieru, Server: "сервер.рф", Port: 1, Username: "u", Password: "p"}
	if err := n.Validate(); err != nil {
		t.Fatalf("IDN server refused: %v", err)
	}
}

// A Clash mieru proxy with a network (ws, from a template) imports as
// mieru over its own transport; a ws transport set by hand is refused.
func TestMieruClashNetwork(t *testing.T) {
	var p ClashProxy
	if err := yaml.Unmarshal([]byte(`{name: M, type: mieru, server: m.example.com, port: 1, username: u, password: p, transport: TCP, network: ws, ws-opts: {path: /x}}`), &p); err != nil {
		t.Fatal(err)
	}
	n, err := FromClash(p)
	if err != nil {
		t.Fatal(err)
	}
	if n.Transport != nil {
		t.Fatalf("transport %+v", n.Transport)
	}
	n.Transport = &Transport{Type: "ws"}
	if n.Validate() == nil {
		t.Fatal("a ws transport on a mieru line was accepted")
	}
}
