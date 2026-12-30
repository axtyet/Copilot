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
	tun.v6 = newV6Watch(dir, tun.reloadV6)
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
