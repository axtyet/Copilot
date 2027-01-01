package linkerkit

import (
	"encoding/json"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/chenhg5/linker/internal/compile"
	"github.com/chenhg5/linker/internal/netinfo"
)

// The app's config gives the tunnel an IPv6 address and route, so the
// system tells apps IPv6 works and they connect to IPv6 addresses: their
// own DNS's, or real answers for names the rules send direct. On a network
// without IPv6 (much home Wi-Fi) DIRECT cannot reach them; the VPN has
// accepted the connection, so the app sees it dropped rather than refused,
// and does not fall back to IPv4 (#520). While the default interface has
// no global IPv6 address, the tunnel changes the config it runs:
//
//   - iOS: compile.NoIPv6Rule first (withNoIPv6). Such connections are
//     refused before the handshake, and apps use IPv4 at once. The route
//     stays, so no IPv6 leaves outside the tunnel when the network gains
//     IPv6 before the tunnel notices.
//   - Android: no IPv6 address on the VPN (compile.WithoutTUNIPv6). Android
//     then refuses IPv6 to the apps itself, as when Linker is off.
//
// The tunnel decides, not the app: the system freezes or ends the app's
// process in the background, and a phone moves from mobile data to Wi-Fi
// mostly then (#624).

// NoIPv6File marks, in the shared directory, that the network had no
// IPv6 when the tunnel last looked: the next start begins that way rather
// than reloading a moment after.
const NoIPv6File = "no-ipv6"

// v6Settle is how long a change must hold before the core reloads: a
// network that is joined gets its IPv6 address a moment after IPv4.
var v6Settle = 2 * time.Second

// ifaceAddrs are an interface's addresses (tests replace it).
var ifaceAddrs = func(name string) ([]netip.Prefix, error) {
	ni, err := net.InterfaceByName(name)
	if err != nil {
		return nil, err
	}
	addrs, err := ni.Addrs()
	if err != nil {
		return nil, err
	}
	var out []netip.Prefix
	for _, a := range addrs {
		if n, ok := a.(*net.IPNet); ok {
			if ip, ok := netip.AddrFromSlice(n.IP); ok {
				ones, _ := n.Mask.Size()
				out = append(out, netip.PrefixFrom(ip.Unmap(), ones))
			}
		}
	}
	return out, nil
}

// v6Watch decides whether the tunnel goes without public IPv6, from the
// default interface (iOS) or its addresses (Android) the platform reports.
type v6Watch struct {
	dir    string
	reload func() // restarts the core with the current choice
	// without is a config changed to run without public IPv6.
	without func(cfg []byte) []byte

	mu      sync.Mutex
	applied bool // the running config goes without public IPv6
	want    bool
	timer   *time.Timer
}

func newV6Watch(dir string, reload func()) *v6Watch {
	_, err := os.Stat(filepath.Join(dir, NoIPv6File))
	none := err == nil
	return &v6Watch{dir: dir, reload: reload, without: withNoIPv6, applied: none, want: none}
}

// startsOn takes the addresses of the network the tunnel starts on, so
// that its first start is right; none known leaves the last choice.
func (w *v6Watch) startsOn(addrs []netip.Prefix) {
	if len(addrs) > 0 {
		w.want = !netinfo.Snapshot{Addrs: addrs}.GlobalIPv6()
	}
}

// defaultInterface is the platform's report of the default interface
// (iOS NWPathMonitor, on every path update). Offline ("") changes nothing.
func (w *v6Watch) defaultInterface(name string) {
	if w == nil || name == "" {
		return
	}
	addrs, err := ifaceAddrs(name)
	if err != nil {
		return
	}
	w.network(addrs)
}

// network is a report of the default network's addresses.
func (w *v6Watch) network(addrs []netip.Prefix) {
	none := !netinfo.Snapshot{Addrs: addrs}.GlobalIPv6()
	w.mu.Lock()
	defer w.mu.Unlock()
	w.want = none
	if w.timer != nil {
		w.timer.Stop()
		w.timer = nil
	}
	if none == w.applied {
		return
	}
	w.timer = time.AfterFunc(v6Settle, w.reload)
}

// refuse is the choice the next start applies, and marks it applied.
func (w *v6Watch) refuse() bool {
	if w == nil {
		return false
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.applied != w.want {
		p := filepath.Join(w.dir, NoIPv6File)
		if w.want {
			_ = os.WriteFile(p, nil, 0o600)
		} else {
			_ = os.Remove(p)
		}
	}
	w.applied = w.want
	return w.applied
}

func (w *v6Watch) stop() {
	if w == nil {
		return
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.timer != nil {
		w.timer.Stop()
		w.timer = nil
	}
}

// withoutTUNIPv6 is cfg with no IPv6 address on the VPN. A config it cannot
// read is returned as it is.
func withoutTUNIPv6(cfg []byte) []byte {
	out, _, err := compile.WithoutTUNIPv6(cfg)
	if err != nil {
		return cfg
	}
	return out
}

// parseAddrs reads a JSON array of addresses with their prefix lengths
// (["192.168.1.5/24", "fe80::1/64"]), leaving out what it cannot read.
func parseAddrs(addrsJSON string) []netip.Prefix {
	var list []string
	if json.Unmarshal([]byte(addrsJSON), &list) != nil {
		return nil
	}
	var out []netip.Prefix
	for _, a := range list {
		if p, err := netip.ParsePrefix(a); err == nil {
			out = append(out, p)
		}
	}
	return out
}

// withNoIPv6 is cfg with compile.NoIPv6Rule first among the route rules.
// A config it cannot read is returned as it is.
func withNoIPv6(cfg []byte) []byte {
	var m map[string]any
	if err := json.Unmarshal(cfg, &m); err != nil {
		return cfg
	}
	route, _ := m["route"].(map[string]any)
	if route == nil {
		route = map[string]any{}
		m["route"] = route
	}
	rules, _ := route["rules"].([]any)
	route["rules"] = append([]any{compile.NoIPv6Rule()}, rules...)
	out, err := json.Marshal(m)
	if err != nil {
		return cfg
	}
	return out
}
