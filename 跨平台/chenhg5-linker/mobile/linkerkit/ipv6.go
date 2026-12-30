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

// The iOS tunnel always has an IPv6 address and route, so iOS tells apps
// IPv6 works and they connect to IPv6 addresses: their own DNS's, or real
// answers for names the rules send direct. On a network without IPv6
// (much home Wi-Fi) DIRECT cannot reach them; the VPN has accepted the
// connection, so the app sees it dropped rather than refused, and does not
// fall back to IPv4 (#520 on Android, where the daemon leaves IPv6 off the
// VPN instead). While the default interface has no global IPv6 address,
// the tunnel runs its config with compile.NoIPv6Rule first: such
// connections are refused before the handshake, and apps use IPv4 at
// once. The route stays, so no IPv6 leaves outside the tunnel when the
// network gains IPv6 before the tunnel notices.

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

// v6Watch decides whether the tunnel refuses public IPv6, from the
// default interface the platform reports.
type v6Watch struct {
	dir    string
	reload func() // restarts the core with the current choice

	mu      sync.Mutex
	applied bool // the running config refuses public IPv6
	want    bool
	timer   *time.Timer
}

func newV6Watch(dir string, reload func()) *v6Watch {
	_, err := os.Stat(filepath.Join(dir, NoIPv6File))
	none := err == nil
	return &v6Watch{dir: dir, reload: reload, applied: none, want: none}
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
	none := !netinfo.Snapshot{Interface: name, Addrs: addrs}.GlobalIPv6()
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
