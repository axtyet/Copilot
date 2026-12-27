package netinfo

import (
	"context"
	"net/netip"
	"testing"
)

func home() Snapshot {
	return Snapshot{
		Interface: "en0", Type: TypeWiFi,
		Addrs:     []netip.Prefix{netip.MustParsePrefix("192.168.1.23/24"), netip.MustParsePrefix("fd00::23/64")},
		Gateway:   netip.MustParseAddr("192.168.1.1"),
		RouterMAC: "a4:2b:b0:01:02:03", SSID: "Home 5G",
	}
}

func TestMatcherEval(t *testing.T) {
	hidden := home()
	hidden.SSID, hidden.SSIDHidden = "", true
	noMAC := home()
	noMAC.RouterMAC = ""
	cases := []struct {
		name string
		m    Matcher
		s    Snapshot
		want Result
	}{
		{"ssid exact", Matcher{SSID: []string{"Home 5G"}}, home(), Match},
		{"ssid glob", Matcher{SSID: []string{"Home*"}}, home(), Match},
		{"ssid ?", Matcher{SSID: []string{"Home ?G"}}, home(), Match},
		{"ssid other", Matcher{SSID: []string{"Office"}}, home(), NoMatch},
		{"ssid case", Matcher{SSID: []string{"home 5g"}}, home(), NoMatch},
		{"ssid hidden", Matcher{SSID: []string{"Home 5G"}}, hidden, Unknown},
		{"router any format", Matcher{Router: []string{"A4-2B-B0-1-2-3"}}, home(), Match},
		{"router other", Matcher{Router: []string{"00:11:22:33:44:55"}}, home(), NoMatch},
		{"router unreadable", Matcher{Router: []string{"a4:2b:b0:01:02:03"}}, noMAC, Unknown},
		{"gateway", Matcher{Gateway: []netip.Addr{netip.MustParseAddr("192.168.1.1")}}, home(), Match},
		{"cidr v4", Matcher{CIDR: []netip.Prefix{netip.MustParsePrefix("192.168.0.0/16")}}, home(), Match},
		{"cidr v6", Matcher{CIDR: []netip.Prefix{netip.MustParsePrefix("fd00::/8")}}, home(), Match},
		{"cidr other", Matcher{CIDR: []netip.Prefix{netip.MustParsePrefix("10.0.0.0/8")}}, home(), NoMatch},
		{"type", Matcher{Type: []string{TypeWiFi}}, home(), Match},
		{"type other", Matcher{Type: []string{TypeEthernet}}, home(), NoMatch},
		// Any condition matching wins over an undecidable one...
		{"match beats unknown", Matcher{SSID: []string{"Home 5G"}, Type: []string{TypeWiFi}}, hidden, Match},
		// ...but an undecidable one makes a miss Unknown, not NoMatch.
		{"unknown beats miss", Matcher{SSID: []string{"Home 5G"}, CIDR: []netip.Prefix{netip.MustParsePrefix("10.0.0.0/8")}}, hidden, Unknown},
		{"empty", Matcher{}, home(), NoMatch},
		{"offline", Matcher{Type: []string{TypeWiFi}, Gateway: []netip.Addr{netip.MustParseAddr("192.168.1.1")}}, Snapshot{}, NoMatch},
	}
	for _, c := range cases {
		if got := c.m.Eval(c.s); got != c.want {
			t.Errorf("%s: %v, want %v", c.name, got, c.want)
		}
	}
}

func TestValidateAndNormalize(t *testing.T) {
	if err := (Matcher{Router: []string{"a4:2b:b0:01:02:03"}, Type: []string{"wifi"}}).Validate(); err != nil {
		t.Fatal(err)
	}
	for _, bad := range []Matcher{{Router: []string{"a4:2b:b0"}}, {Router: []string{"zz:2b:b0:01:02:03"}}, {Type: []string{"cellular"}}, {SSID: []string{""}}} {
		if bad.Validate() == nil {
			t.Errorf("%+v accepted", bad)
		}
	}
	if m, ok := NormalizeMAC("0:1A:b:c:d:e"); !ok || m != "00:1a:0b:0c:0d:0e" {
		t.Fatalf("normalize = %q %v", m, ok)
	}
}

func TestFingerprint(t *testing.T) {
	a, b := home(), home()
	b.Addrs = []netip.Prefix{b.Addrs[1], b.Addrs[0]}
	if a.Fingerprint() != b.Fingerprint() {
		t.Fatal("address order changed the fingerprint")
	}
	b.RouterMAC = "00:11:22:33:44:55"
	if a.Fingerprint() == b.Fingerprint() {
		t.Fatal("another router, same fingerprint")
	}
}

func TestGlob(t *testing.T) {
	for _, c := range []struct {
		p, n string
		ok   bool
	}{{"*", "", true}, {"a*b", "ab", true}, {"a*b", "axxb", true}, {"a*b", "axxc", false}, {"家里*", "家里的网", true}, {"?", "家", true}, {"a?", "a", false}} {
		if glob(c.p, c.n) != c.ok {
			t.Errorf("glob(%q, %q) = %v", c.p, c.n, !c.ok)
		}
	}
}

func TestParsers(t *testing.T) {
	iface, gw := parseRouteGet(`   route to: default
destination: default
       mask: default
    gateway: 192.168.1.1
  interface: en0
      flags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>`)
	if iface != "en0" || gw != netip.MustParseAddr("192.168.1.1") {
		t.Fatalf("route get = %s %s", iface, gw)
	}

	iface, gw = parseNetstatDefault(`Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            link#22            UCSg                utun4
default            192.168.1.1        UGScIg                en0
127                127.0.0.1          UCS                   lo0`)
	if iface != "en0" || gw != netip.MustParseAddr("192.168.1.1") {
		t.Fatalf("netstat under tunnel = %s %s", iface, gw)
	}

	types := parseHardwarePorts(`
Hardware Port: Ethernet Adapter (en4)
Device: en4
Ethernet Address: aa:bb:cc:dd:ee:01

Hardware Port: Wi-Fi
Device: en0
Ethernet Address: aa:bb:cc:dd:ee:02

Hardware Port: Thunderbolt Bridge
Device: bridge0
Ethernet Address: N/A`)
	if types["en0"] != TypeWiFi || types["en4"] != TypeEthernet || types["bridge0"] != TypeOther {
		t.Fatalf("hardware ports = %v", types)
	}

	if ssid, hidden := parseGetSummary("<dictionary> {\n  BSSID : <redacted>\n  SSID : <redacted>\n}"); ssid != "" || !hidden {
		t.Fatalf("redacted summary = %q %v", ssid, hidden)
	}
	if ssid, hidden := parseGetSummary("<dictionary> {\n  BSSID : 0:11:22:33:44:55\n  SSID : Home 5G\n}"); ssid != "Home 5G" || hidden {
		t.Fatalf("summary = %q %v", ssid, hidden)
	}

	if m := parseArp("? (192.168.1.1) at a4:2b:b0:1:2:3 on en0 ifscope [ethernet]"); m != "a4:2b:b0:01:02:03" {
		t.Fatalf("mac arp = %q", m)
	}
	if m := parseArp("\nInterface: 192.168.1.23 --- 0x7\n  Internet Address      Physical Address      Type\n  192.168.1.1           a4-2b-b0-01-02-03     dynamic\n"); m != "a4:2b:b0:01:02:03" {
		t.Fatalf("windows arp = %q", m)
	}
	if m := parseArp("? (192.168.1.1) at (incomplete) on en0 ifscope [ethernet]"); m != "" {
		t.Fatalf("incomplete arp = %q", m)
	}

	iface, gw = parseProcRoute(`Iface	Destination	Gateway 	Flags	RefCnt	Use	Metric	Mask		MTU	Window	IRTT
eth0	00000000	0101A8C0	0003	0	0	100	00000000	0	0	0
wlan0	00000000	0102A8C0	0003	0	0	600	00000000	0	0	0
eth0	0001A8C0	00000000	0001	0	0	100	00FFFFFF	0	0	0`)
	if iface != "eth0" || gw != netip.MustParseAddr("192.168.1.1") {
		t.Fatalf("proc route = %s %s", iface, gw)
	}
	if m := parseProcArp("IP address       HW type     Flags       HW address            Mask     Device\n192.168.1.1      0x1         0x2         a4:2b:b0:01:02:03     *        eth0\n", gw); m != "a4:2b:b0:01:02:03" {
		t.Fatalf("proc arp = %q", m)
	}

	if ssid, hidden := parseNetshWLAN("    Name                   : Wi-Fi\n    State                  : connected\n    SSID                   : Office\n    BSSID                  : a4:2b:b0:01:02:03\n"); ssid != "Office" || hidden {
		t.Fatalf("netsh = %q %v", ssid, hidden)
	}
	if _, hidden := parseNetshWLAN("Network shell commands need location permission to access WLAN information.\n"); !hidden {
		t.Fatal("netsh without location permission not hidden")
	}
}

// Current must not fail wherever the tests run (offline counts as a result).
func TestCurrentRuns(t *testing.T) {
	s, err := Current(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("online=%v type=%q addrs=%d gateway=%v mac?=%v ssid?=%v hidden=%v", s.Online(), s.Type, len(s.Addrs), s.Gateway.IsValid(), s.RouterMAC != "", s.SSID != "", s.SSIDHidden)
}

func TestGlobalIPv6(t *testing.T) {
	for _, c := range []struct {
		addrs []string
		want  bool
	}{
		{nil, false},
		{[]string{"192.168.1.2/24"}, false},
		{[]string{"192.168.1.2/24", "fd00::2/64"}, false},    // unique local
		{[]string{"fe80::1/64"}, false},                      // link-local
		{[]string{"::ffff:192.168.1.2/120"}, false},          // IPv4 in IPv6
		{[]string{"192.168.1.2/24", "2001:db8::2/64"}, true}, // global
	} {
		var s Snapshot
		for _, a := range c.addrs {
			s.Addrs = append(s.Addrs, netip.MustParsePrefix(a))
		}
		if got := s.GlobalIPv6(); got != c.want {
			t.Errorf("%v: GlobalIPv6 = %v", c.addrs, got)
		}
	}
}
