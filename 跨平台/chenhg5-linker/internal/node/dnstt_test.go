package node

import (
	"encoding/base64"
	"errors"
	"strings"
	"testing"
)

const testDNSTTKey = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

// slipnetLink builds a slipnet:// link from its fields by index.
func slipnetLink(fields map[int]string, n int, enc *base64.Encoding) string {
	f := make([]string, n)
	for i, v := range fields {
		f[i] = v
	}
	return "slipnet://" + enc.EncodeToString([]byte(strings.Join(f, "|")))
}

func TestSlipNetDNSTT(t *testing.T) {
	needDNSTT(t)
	link := slipnetLink(map[int]string{0: "18", 1: "dnstt", 2: "Moscow", 3: "t.example.com", 4: "8.8.8.8:53:0,1.1.1.1",
		8: "10880", 11: strings.ToUpper(testDNSTTKey), 12: "u", 13: "p", 22: "udp"}, 70, base64.StdEncoding)
	n, err := ParseURI(link)
	if err != nil {
		t.Fatal(err)
	}
	if n.Type != TypeSOCKS || n.Name != "Moscow" || n.Server != "127.0.0.1" || n.Port != 1080 || n.Username != "u" || n.Password != "p" {
		t.Fatalf("node %+v", n)
	}
	if d := n.DNSTT; d == nil || d.Domain != "t.example.com" || d.PublicKey != testDNSTTKey || d.Resolver != "udp://8.8.8.8:53" {
		t.Fatalf("dnstt %+v", n.DNSTT)
	}
	if !strings.Contains(strings.Join(n.CredentialFields(), ","), "dnstt.public_key") {
		t.Fatalf("credential fields %v", n.CredentialFields())
	}
}

func TestSlipNetDNSTTSSH(t *testing.T) {
	needDNSTT(t)
	// Unpadded base64, wrapped over lines as a terminal shows it.
	link := slipnetLink(map[int]string{0: "17", 1: "dnstt_ssh", 3: "s.example.com", 4: "",
		11: testDNSTTKey, 14: "1", 15: "root", 16: "pw", 17: "2222", 22: "tls"}, 23, base64.RawStdEncoding)
	link = link[:30] + "\n  " + link[30:]
	n, err := ParseURI(link)
	if err != nil {
		t.Fatal(err)
	}
	if n.Type != TypeSSH || n.Name != "s.example.com" || n.Port != 2222 || n.Username != "root" || n.Password != "pw" {
		t.Fatalf("node %+v", n)
	}
	// No resolver listed: the network's own.
	if n.DNSTT.Resolver != "system" {
		t.Fatalf("resolver %q", n.DNSTT.Resolver)
	}
}

func TestSlipNetResolvers(t *testing.T) {
	for _, tc := range []struct{ transport, list, doh, want string }{
		{"udp", "9.9.9.9", "", "udp://9.9.9.9:53"},
		{"tcp", " ,9.9.9.9:5353", "", "tcp://9.9.9.9:5353"},
		{"tls", "dns.example:8853:x", "", "tls://dns.example:8853"},
		{"tls", "1.1.1.1", "", "tls://1.1.1.1:853"},
		{"https", "8.8.8.8", "https://dns.google/dns-query", "https://dns.google/dns-query"},
		{"", "[2001:db8::1]:53", "", "udp://[2001:db8::1]:53"},
		{"", "2001:db8::1", "", "udp://[2001:db8::1]:53"},
	} {
		got, err := slipnetResolver(tc.transport, tc.list, tc.doh)
		if err != nil || got != tc.want {
			t.Errorf("%q %q: %q, %v; want %q", tc.transport, tc.list, got, err, tc.want)
		}
	}
	for _, tc := range []struct{ transport, list, doh string }{
		{"https", "", ""},
		{"quic", "1.1.1.1", ""},
		{"udp", "1.1.1.1:99999", ""},
		{"udp", "[::1", ""},
	} {
		if got, err := slipnetResolver(tc.transport, tc.list, tc.doh); err == nil {
			t.Errorf("%q %q: %q, want an error", tc.transport, tc.list, got)
		}
	}
}

func TestSlipNetRefused(t *testing.T) {
	needDNSTT(t)
	secret := "hunter2-secret"
	for name, tc := range map[string]struct{ link, want string }{
		"other type":  {slipnetLink(map[int]string{0: "18", 1: "sayedns", 3: "t.example.com", 11: testDNSTTKey, 13: secret}, 23, base64.StdEncoding), "sayedns profiles are not supported"},
		"few fields":  {slipnetLink(map[int]string{0: "18", 1: "dnstt", 2: secret}, 5, base64.StdEncoding), "not a SlipNet profile"},
		"not base64":  {"slipnet://" + secret + "!!", "not a SlipNet profile"},
		"bad key":     {slipnetLink(map[int]string{0: "18", 1: "dnstt", 3: "t.example.com", 11: "abcd"}, 23, base64.StdEncoding), "public_key"},
		"no domain":   {slipnetLink(map[int]string{0: "18", 1: "dnstt", 11: testDNSTTKey}, 23, base64.StdEncoding), "needs a domain"},
		"encrypted":   {"slipnet-enc://AAAA", "encrypted SlipNet profile"},
		"type secret": {slipnetLink(map[int]string{1: secret + " x"}, 23, base64.StdEncoding), "? profiles"},
	} {
		_, err := ParseURI(tc.link)
		if err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Errorf("%s: %v, want %q", name, err, tc.want)
		}
		if err != nil && strings.Contains(err.Error(), secret) {
			t.Errorf("%s: the error repeats the link: %v", name, err)
		}
	}
}

func TestDNSTTValidate(t *testing.T) {
	ok := Node{Name: "T", Type: TypeSOCKS, Server: "127.0.0.1", Port: 1080, DNSTT: &DNSTT{Domain: "t.example.com", PublicKey: testDNSTTKey}}
	if err := ok.Validate(); err != nil {
		t.Fatal(err)
	}
	for name, change := range map[string]func(n *Node){
		"vless":       func(n *Node) { n.Type, n.UUID = TypeVLESS, "b831381d-6324-4d53-ad4f-8cda48b30811" },
		"tls":         func(n *Node) { n.Type, n.TLS = TypeHTTP, &TLS{Enabled: true} },
		"no key":      func(n *Node) { n.DNSTT.PublicKey = "" },
		"short key":   func(n *Node) { n.DNSTT.PublicKey = "abcd" },
		"no domain":   func(n *Node) { n.DNSTT.Domain = " " },
		"long domain": func(n *Node) { n.DNSTT.Domain = strings.Repeat("abcdefghij.", 12) + "com" },
		"label":       func(n *Node) { n.DNSTT.Domain = "t..example.com" },
		"resolver":    func(n *Node) { n.DNSTT.Resolver = "quic://dns.adguard.com" },
		"no host":     func(n *Node) { n.DNSTT.Resolver = "udp://:53" },
		"bad port":    func(n *Node) { n.DNSTT.Resolver = "1.1.1.1:99999" },
		"bad url":     func(n *Node) { n.DNSTT.Resolver = "https://[::1" },
	} {
		n := ok
		d := *ok.DNSTT
		n.DNSTT = &d
		change(&n)
		if err := n.Validate(); err == nil {
			t.Errorf("%s: no error", name)
		}
	}
	// Restored without its key: kept, and refused at compile.
	n := ok
	n.DNSTT = &DNSTT{Domain: "t.example.com"}
	n.MissingCredentials, n.MissingFields = true, []string{"dnstt.public_key"}
	if err := n.Validate(); err != nil {
		t.Fatal(err)
	}
	for _, r := range []string{"", "system", "1.1.1.1", "udp://1.1.1.1:53", "tcp://1.1.1.1", "tls://dns.google", "https://dns.google/dns-query"} {
		n := ok
		n.DNSTT = &DNSTT{Domain: "t.example.com", PublicKey: testDNSTTKey, Resolver: r}
		if err := n.Validate(); err != nil {
			t.Errorf("resolver %q: %v", r, err)
		}
	}
}

func TestDNSTTNotExported(t *testing.T) {
	n := Node{Name: "T", Type: TypeSOCKS, Server: "127.0.0.1", Port: 1080, DNSTT: &DNSTT{Domain: "t.example.com", PublicKey: testDNSTTKey}}
	if _, _, err := ShareURI(n); !errors.Is(err, ErrDNSTTExport) {
		t.Errorf("share link: %v", err)
	}
	if _, err := ToClash(n); !errors.Is(err, ErrDNSTTExport) {
		t.Errorf("clash: %v", err)
	}
}

func needDNSTT(t *testing.T) {
	t.Helper()
	if !DNSTTBuilt {
		t.Skip("built without with_dnstt")
	}
}

// Without the tunnel in the build, slipnet:// links are refused, not
// imported as lines that never connect.
func TestSlipNetNotBuilt(t *testing.T) {
	if DNSTTBuilt {
		t.Skip("built with with_dnstt")
	}
	link := slipnetLink(map[int]string{0: "18", 1: "dnstt", 3: "t.example.com", 11: testDNSTTKey}, 23, base64.StdEncoding)
	if _, err := ParseURI(link); err == nil || !strings.Contains(err.Error(), "no DNS tunnel") {
		t.Fatalf("import: %v", err)
	}
}
