package linkerkit

import (
	"bufio"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"sync/atomic"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/compile"
	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/core/singbox"
	"github.com/chenhg5/linker/internal/profile"
	tun "github.com/sagernet/sing-tun"
)

// The watch reloads once the default interface loses or gains global IPv6
// and the change has held, remembers the choice for the next start, and
// ignores reports that change nothing (or say offline).
func TestV6WatchFollowsTheNetwork(t *testing.T) {
	addrs := map[string][]netip.Prefix{
		"en0": {netip.MustParsePrefix("192.168.1.5/24"), netip.MustParsePrefix("fe80::1/64"), netip.MustParsePrefix("fd00::5/64")},
		"en1": {netip.MustParsePrefix("192.168.1.5/24"), netip.MustParsePrefix("2001:db8::5/64")},
	}
	oldAddrs, oldSettle := ifaceAddrs, v6Settle
	t.Cleanup(func() { ifaceAddrs, v6Settle = oldAddrs, oldSettle })
	ifaceAddrs = func(name string) ([]netip.Prefix, error) { return addrs[name], nil }
	v6Settle = 20 * time.Millisecond

	dir := t.TempDir()
	var reloads atomic.Int32
	w := newV6Watch(dir, func() { reloads.Add(1) })
	settle := func(want int32) {
		t.Helper()
		time.Sleep(10 * v6Settle)
		if got := reloads.Load(); got != want {
			t.Fatalf("reloads = %d, want %d", got, want)
		}
	}
	marker := func() bool {
		_, err := os.Stat(filepath.Join(dir, NoIPv6File))
		return err == nil
	}

	if w.refuse() {
		t.Fatal("refusing IPv6 before the network was known")
	}
	w.defaultInterface("en1") // has IPv6: nothing to do
	settle(0)
	w.defaultInterface("en0") // a unique local address is not IPv6 internet
	settle(1)
	if !w.refuse() || !marker() {
		t.Fatal("no IPv6 refusal after a network without IPv6")
	}
	w.defaultInterface("en0")
	w.defaultInterface("")
	settle(1)

	// A new tunnel on the same network starts refusing.
	if w2 := newV6Watch(dir, func() {}); !w2.refuse() {
		t.Fatal("the next start forgot the network had no IPv6")
	}

	// Joining a network without IPv6 and leaving it within the settle time
	// reloads nothing.
	w.defaultInterface("en1")
	w.defaultInterface("en0")
	settle(1)

	w.defaultInterface("en1")
	settle(2)
	if w.refuse() || marker() {
		t.Fatal("still refusing IPv6 on a network with it")
	}
	w.stop()
}

// The rule refuses public IPv6 (recorded as an IPv6 refusal) and leaves
// IPv4 and private IPv6 alone. The iOS config with it passes the app's check.
func TestNoIPv6Rule(t *testing.T) {
	p, err := profile.Parse([]byte(`
mode: rule
proxies:
  - {name: SS, type: shadowsocks, server: 10.0.2.2, port: 28388, method: aes-128-gcm, password: test}
groups:
  - {name: Proxy, type: select, proxies: [SS, DIRECT]}
rules:
  - GEOIP,CN,DIRECT
  - MATCH,Proxy
`))
	if err != nil {
		t.Fatal(err)
	}
	r, err := p.Resolve(nil)
	if err != nil {
		t.Fatal(err)
	}
	res, err := compile.SingBox(r, compile.Options{Platform: compile.PlatformIOS})
	if err != nil {
		t.Fatal(err)
	}
	if err := newVPNCore(t.TempDir(), nil).Check(withNoIPv6(res.JSON())); err != nil {
		t.Fatalf("iOS config with the rule: %v", err)
	}

	target := httptestServer(t)
	port := freePort(t)
	cfg := fmt.Sprintf(`{"log":{"level":"error"},"inbounds":[{"type":"mixed","tag":"tun-in","listen":"127.0.0.1","listen_port":%d}],"outbounds":[{"type":"direct","tag":"DIRECT"}],"route":{"final":"DIRECT"}}`, port)
	cfg = string(withNoIPv6([]byte(cfg)))
	var m struct {
		Route struct{ Rules []map[string]any }
	}
	if err := json.Unmarshal([]byte(cfg), &m); err != nil || len(m.Route.Rules) != 1 || m.Route.Rules[0]["action"] != "reject" {
		t.Fatalf("route rules after withNoIPv6: %v (%v)", m.Route.Rules, err)
	}
	c := singbox.New()
	if err := c.Start([]byte(cfg)); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Stop() })

	connect := func(dest string) int { return connectVia(t, port, dest) }
	_ = connect("[2001:db8::1]:443")
	if code := connect(target); code != http.StatusOK {
		t.Fatalf("IPv4 refused: %d", code)
	}
	_ = connect("[fd00::1]:443") // private: left alone (and unreachable here)
	if got := refusedV6(t, c, 1); len(got) != 1 || got[0] != "2001:db8::1" {
		t.Fatalf("refused %v, want only 2001:db8::1", got)
	}
}

// The tunnel starts refusing when the network last had no IPv6, and
// reloads without the refusal once the default interface has IPv6.
func TestTunnelFollowsIPv6(t *testing.T) {
	dir, err := os.MkdirTemp("", "lk") // unix sockets want a short path
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	if err := os.WriteFile(filepath.Join(dir, NoIPv6File), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	oldAddrs, oldSettle, oldLoad := ifaceAddrs, v6Settle, loadConfig
	t.Cleanup(func() { ifaceAddrs, v6Settle, loadConfig = oldAddrs, oldSettle, oldLoad })
	ifaceAddrs = func(string) ([]netip.Prefix, error) {
		return []netip.Prefix{netip.MustParsePrefix("2001:db8::5/64")}, nil
	}
	v6Settle = 10 * time.Millisecond
	port := freePort(t)
	cfg := fmt.Sprintf(`{"log":{"level":"error"},"inbounds":[{"type":"mixed","tag":"tun-in","listen":"127.0.0.1","listen_port":%d}],"outbounds":[{"type":"direct","tag":"DIRECT"}],"route":{"final":"DIRECT"}}`, port)
	loadConfig = func(string) ([]byte, error) { return []byte(cfg), nil }

	c := singbox.New()
	tun := &Tunnel{dir: dir}
	tun.v6 = newV6Watch(dir, func() { _ = tun.Restart() })
	if _, err := tun.start(c); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { tun.Close() })
	_ = connectVia(t, port, "[2001:db8::1]:443")
	if got := refusedV6(t, c, 1); len(got) != 1 {
		t.Fatalf("not refusing at start: %v", got)
	}

	tun.v6.defaultInterface("en0")
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(20 * time.Millisecond) {
		if _, err := os.Stat(filepath.Join(dir, NoIPv6File)); err != nil && c.Running() {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("no reload after the network gained IPv6")
		}
	}
	_ = connectVia(t, port, "[2001:db8::2]:443")
	if got := refusedV6(t, c, 0); slices.Contains(got, "2001:db8::2") {
		t.Fatalf("still refusing: %v", got)
	}
}

// #624: on Android the tunnel itself takes IPv6 off the VPN when the phone
// moves from mobile data with IPv6 to Wi-Fi without, and puts it back on
// the way out. The app takes no part: it may be suspended. A line picked
// meanwhile stays picked.
func TestAndroidTunnelFollowsIPv6(t *testing.T) {
	dir, err := os.MkdirTemp("", "lk") // unix sockets want a short path
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	oldSettle, oldLoad := v6Settle, loadConfig
	t.Cleanup(func() { v6Settle, loadConfig = oldSettle, oldLoad })
	v6Settle = 50 * time.Millisecond
	port := freePort(t)
	cfg := fmt.Sprintf(`{"log":{"level":"error"},"inbounds":[{"type":"mixed","tag":"tun-in","listen":"127.0.0.1","listen_port":%d}],"outbounds":[{"type":"selector","tag":"Proxy","outbounds":["A","B"],"default":"A"},{"type":"direct","tag":"A"},{"type":"direct","tag":"B"}],"route":{"final":"Proxy"}}`, port)
	loadConfig = func(string) ([]byte, error) { return []byte(cfg), nil }

	const (
		mobile   = `["2409:8900:1:2::5/64"]`
		wifi4    = `["fe80::1/64","192.168.1.23/24","fd00::23/64"]`
		wifiBoth = `["192.168.1.23/24","2001:db8::23/64"]`
	)
	pl := newPlatform(checkOnly{})
	c := singbox.New()
	tun := &Tunnel{dir: dir}
	tun.watchAndroidV6(pl, mobile)
	// The core here listens on a port rather than a VPN: count the starts
	// without IPv6.
	var without atomic.Int32
	tun.v6.without = func(cfg []byte) []byte {
		without.Add(1)
		return withoutTUNIPv6(cfg)
	}
	var reloads atomic.Int32
	reload := tun.v6.reload
	tun.v6.reload = func() { reload(); reloads.Add(1) }
	if _, err := tun.start(c); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { tun.Close() })
	if without.Load() != 0 {
		t.Fatal("started without IPv6 on a network with it")
	}
	if err := (tunnelCore{c, tun}).Select("Proxy", "B"); err != nil {
		t.Fatal(err)
	}
	report := pl.CreateDefaultInterfaceMonitor(nil).(InterfaceListener).UpdateAddresses
	settled := func(what string, wantReloads, wantWithout int32) {
		t.Helper()
		for deadline := time.Now().Add(5 * time.Second); reloads.Load() < wantReloads && time.Now().Before(deadline); {
			time.Sleep(10 * time.Millisecond)
		}
		time.Sleep(4 * v6Settle)
		if r, w := reloads.Load(), without.Load(); r != wantReloads || w != wantWithout {
			t.Fatalf("%s: %d reloads and %d starts without IPv6, want %d and %d", what, r, w, wantReloads, wantWithout)
		}
		if !tun.Running() {
			t.Fatalf("%s: the core stopped", what)
		}
	}

	report(mobile)
	settled("mobile data", 0, 0)
	report(`[]`) // the Wi-Fi is still coming up
	report(wifi4)
	settled("Wi-Fi without IPv6", 1, 1)
	groups, err := c.Groups()
	if err != nil {
		t.Fatal(err)
	}
	if i := slices.IndexFunc(groups, func(g core.GroupState) bool { return g.Name == "Proxy" }); i < 0 || groups[i].Now != "B" {
		t.Fatalf("the line picked before the move is gone: %+v", groups)
	}
	report(wifi4)
	settled("the same Wi-Fi", 1, 1)
	report(mobile)
	settled("mobile data again", 2, 1)
	// Wi-Fi with IPv6, whose IPv6 address comes a moment after IPv4.
	report(wifi4)
	report(wifiBoth)
	settled("Wi-Fi with IPv6", 2, 1)
}

// The network the VPN starts on decides its first start; when it is not
// known, the last choice holds.
func TestTunnelStartsOnItsNetwork(t *testing.T) {
	dir := t.TempDir()
	for _, c := range []struct {
		addrs   string
		without bool
	}{{"", false}, {`["192.168.1.5/24"]`, true}, {"", true}, {`["2001:db8::5/64"]`, false}, {"[]", false}} {
		tun := &Tunnel{dir: dir}
		tun.watchAndroidV6(newPlatform(checkOnly{}), c.addrs)
		if got := tun.v6.refuse(); got != c.without {
			t.Fatalf("on %q: without IPv6 %v, want %v", c.addrs, got, c.without)
		}
	}
}

// What the VPN is built from (TunOptions) has no trace of IPv6 when the
// tunnel leaves it out: Android would take an excluded IPv6 route as a VPN
// that carries IPv6.
func TestAndroidVPNWithoutIPv6(t *testing.T) {
	p, err := profile.Parse([]byte("tun_preserve_tailscale: true\nrules: [\"MATCH,DIRECT\"]\n"))
	if err != nil {
		t.Fatal(err)
	}
	r, err := p.Resolve(nil)
	if err != nil {
		t.Fatal(err)
	}
	res, err := compile.SingBox(r, compile.Options{Platform: compile.PlatformAndroid, SelfUID: 10123})
	if err != nil {
		t.Fatal(err)
	}
	options := func(cfg []byte) TunOptions {
		t.Helper()
		if err := newVPNCore(t.TempDir(), nil).Check(cfg); err != nil {
			t.Fatal(err)
		}
		var c struct {
			Inbounds []struct {
				Type    string         `json:"type"`
				Address []netip.Prefix `json:"address"`
				Exclude []netip.Prefix `json:"route_exclude_address"`
			} `json:"inbounds"`
		}
		if err := json.Unmarshal(cfg, &c); err != nil {
			t.Fatal(err)
		}
		o := tun.Options{AutoRoute: true}
		for _, in := range c.Inbounds {
			if in.Type != "tun" {
				continue
			}
			for _, a := range in.Address {
				if a.Addr().Is4() {
					o.Inet4Address = append(o.Inet4Address, a)
				} else {
					o.Inet6Address = append(o.Inet6Address, a)
				}
			}
			for _, a := range in.Exclude {
				if a.Addr().Is4() {
					o.Inet4RouteExcludeAddress = append(o.Inet4RouteExcludeAddress, a)
				} else {
					o.Inet6RouteExcludeAddress = append(o.Inet6RouteExcludeAddress, a)
				}
			}
		}
		to, err := tunOptionsFor(&o)
		if err != nil {
			t.Fatal(err)
		}
		return to
	}
	if o := options(res.JSON()); len(o.Inet6Address) != 1 || len(o.Inet6Excludes) != 1 {
		t.Fatalf("with IPv6: %+v", o)
	}
	o := options(withoutTUNIPv6(res.JSON()))
	if len(o.Inet4Address) != 1 || len(o.Inet4Excludes) != 1 || len(o.Inet6Address)+len(o.Inet6Routes)+len(o.Inet6Excludes) != 0 {
		t.Fatalf("without IPv6: %+v", o)
	}
}

// connectVia sends an HTTP CONNECT for dest to the mixed inbound on port
// and returns the status, 0 when the connection closed first.
func connectVia(t *testing.T, port int, dest string) int {
	t.Helper()
	conn, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", port), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(3 * time.Second))
	fmt.Fprintf(conn, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", dest, dest)
	resp, err := http.ReadResponse(bufio.NewReader(conn), nil)
	if err != nil {
		return 0
	}
	// Wait for the core to finish with it, so a refusal is recorded.
	_, _ = bufio.NewReader(resp.Body).ReadByte()
	resp.Body.Close()
	return resp.StatusCode
}

// refusedV6 is the destinations c refused as public IPv6, waiting up to
// a few seconds for want of them (want 0: a short wait).
func refusedV6(t *testing.T, c *singbox.Core, want int) []string {
	t.Helper()
	wait := 5 * time.Second
	if want == 0 {
		wait = 300 * time.Millisecond
	}
	var refused []string
	for deadline := time.Now().Add(wait); ; time.Sleep(50 * time.Millisecond) {
		got, _, err := c.ClosedConnections(0)
		if err != nil {
			t.Fatal(err)
		}
		refused = refused[:0]
		for _, r := range got {
			if r.ErrorCode == core.ReasonConnIPv6Off {
				refused = append(refused, r.DestIP)
			}
		}
		if (want > 0 && len(refused) >= want) || time.Now().After(deadline) {
			return refused
		}
	}
}

func httptestServer(t *testing.T) string {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	srv := &http.Server{Handler: http.NotFoundHandler(), ReadHeaderTimeout: time.Second}
	go srv.Serve(ln)
	t.Cleanup(func() { srv.Close() })
	return ln.Addr().String()
}
