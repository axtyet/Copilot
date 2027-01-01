package linkerkit

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"sync"
	"time"

	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/core/remote"
	"github.com/chenhg5/linker/internal/core/singbox"
)

// Files in the directory the app and its VPN share (the App Group
// container on iOS, the app's files directory on Android).
const (
	// ConfigFile is the compiled core config the tunnel starts from. The
	// app rewrites it whenever the profile or a line choice changes, so
	// the tunnel can start without the app (Control Center, Shortcuts,
	// On-Demand). It holds node secrets: mode 0600.
	ConfigFile = "tunnel.json"
	// SocketFile is the tunnel's control socket (internal/core/remote).
	// Unix socket paths are limited to 104 bytes; App Group paths are
	// about 90, so the name stays short.
	SocketFile = "l.sock"
	// HomeDir holds the daemon's files (profile, subscriptions, rule sets).
	HomeDir = "linker"
)

// MemoryLimit is the Go runtime's soft limit in the iOS Packet Tunnel,
// below the extension's limit (about 50 MiB, which iOS enforces by killing
// it). Android has no such limit for a VpnService.
const MemoryLimit = 45 << 20

// Tunnel is the core running in the VPN: the iOS Packet Tunnel or the
// Android VpnService.
type Tunnel struct {
	dir  string
	core *singbox.Core
	ln   net.Listener
	srv  *http.Server
	mu   sync.Mutex
	perf *perfSaver
	cfg  []byte            // the config the core last started from, as given
	pick map[string]string // lines picked since then, by group
	v6   *v6Watch          // no public IPv6 while the network has none
}

// StartTunnel starts the core from dir's ConfigFile with p as its
// platform, and serves the control socket in dir (the directory NewManager
// got).
func StartTunnel(dir string, p Platform) (*Tunnel, error) {
	return StartTunnelOn(dir, "", p)
}

// StartTunnelOn is StartTunnel on a network whose addresses the platform
// knows already, as InterfaceListener.UpdateAddresses takes them ("" when
// it does not): the VPN starts right, with IPv6 or without.
func StartTunnelOn(dir, addrsJSON string, p Platform) (*Tunnel, error) {
	if p == nil {
		return nil, errors.New("linkerkit: no platform")
	}
	pl := newPlatform(p)
	t := &Tunnel{dir: dir}
	switch runtime.GOOS {
	case "ios":
		debug.SetMemoryLimit(MemoryLimit)
		debug.SetGCPercent(50)
		t.v6 = newV6Watch(dir, func() { _ = t.Restart() })
		pl.onDefault = t.v6.defaultInterface
	case "android":
		t.watchAndroidV6(pl, addrsJSON)
	}
	return t.start(singbox.NewWithPlatform(pl))
}

// watchAndroidV6 has the VPN go without IPv6 while the network, as pl
// reports it, has none.
func (t *Tunnel) watchAndroidV6(pl *platform, addrsJSON string) {
	t.v6 = newV6Watch(t.dir, func() { _ = t.Restart() })
	t.v6.without = withoutTUNIPv6
	t.v6.startsOn(parseAddrs(addrsJSON))
	pl.onAddrs = t.v6.network
}

// loadConfig reads the tunnel config. Tests replace it to swap the TUN
// inbound for a local proxy port.
var loadConfig = func(dir string) ([]byte, error) {
	return os.ReadFile(filepath.Join(dir, ConfigFile))
}

func startTunnel(dir string, c *singbox.Core) (*Tunnel, error) {
	return (&Tunnel{dir: dir}).start(c)
}

func (t *Tunnel) start(c *singbox.Core) (*Tunnel, error) {
	dir := t.dir
	cfg, err := loadConfig(dir)
	if err != nil {
		return nil, fmt.Errorf("read the tunnel config (open Linker once): %w", err)
	}
	t.core = c
	t.perf = startPerf(dir, c) // before the core starts its samples
	if err := t.startCore(cfg); err != nil {
		t.v6.stop()
		return nil, err
	}
	sock := filepath.Join(dir, SocketFile)
	_ = os.Remove(sock) // left behind by a tunnel that was killed
	ln, err := net.Listen("unix", sock)
	if err != nil {
		_ = c.Stop()
		return nil, fmt.Errorf("control socket: %w", err)
	}
	_ = os.Chmod(sock, 0o600)
	t.ln = ln
	srv := &http.Server{Handler: remote.Handler(tunnelCore{c, t}), ReadHeaderTimeout: 10 * time.Second}
	t.srv = srv
	go func() { _ = srv.Serve(ln) }() // not t.srv: Close clears it
	return t, nil
}

// Reload restarts the core from the ConfigFile (the app changed it while
// the socket was not reachable).
func (t *Tunnel) Reload() error {
	t.mu.Lock()
	defer t.mu.Unlock()
	cfg, err := loadConfig(t.dir)
	if err != nil {
		return err
	}
	err = t.startCore(cfg)
	debug.FreeOSMemory()
	return err
}

// startCore starts the core from cfg, without public IPv6 while the
// network has none (v6Watch). Callers hold t.mu, or own t alone.
func (t *Tunnel) startCore(cfg []byte) error {
	t.cfg, t.pick = cfg, nil
	if t.v6.refuse() {
		cfg = t.v6.without(cfg)
	}
	return t.core.Start(cfg)
}

// Restart starts the core again on the config it runs and the lines picked
// since, and has the platform open the tunnel again: the network gained or
// lost IPv6, or the tunnel's routes change (Android: a hotspot started).
// It does nothing when no core runs.
func (t *Tunnel) Restart() error {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.cfg == nil || !t.core.Running() {
		return nil
	}
	cfg := t.cfg
	for g, m := range t.pick {
		if next, err := withSelected(cfg, g, m); err == nil {
			cfg = next
		}
	}
	return t.startCore(cfg)
}

// Running reports whether the core runs: after a Reload that failed, the
// config before it may run again, or nothing does (then the VPN should
// stop rather than hold apps' traffic with no core behind it).
func (t *Tunnel) Running() bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.core.Running()
}

// Sleep is NEPacketTunnelProvider.sleep (or the device going idle):
// give memory back.
func (t *Tunnel) Sleep() {
	t.perf.save()
	debug.FreeOSMemory()
}

// Wake is NEPacketTunnelProvider.wake.
func (t *Tunnel) Wake() {}

// Close stops the socket and the core.
func (t *Tunnel) Close() error {
	t.v6.stop()
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.srv != nil {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		_ = t.srv.Shutdown(ctx)
		cancel()
		t.srv = nil
		_ = os.Remove(filepath.Join(t.dir, SocketFile))
	}
	err := t.core.Stop()
	t.perf.save()
	return err
}

// tunnelCore is the core as the control socket offers it. Stopping it
// alone would leave the VPN up with nothing behind it, so the app ends the
// VPN instead (Host.StopVPN). Start reloads.
type tunnelCore struct {
	*singbox.Core
	t *Tunnel
}

func (tunnelCore) Stop() error {
	return errors.New("stop the VPN instead of the core")
}

// Start is the app's new config: as Reload, with the tunnel's own choices.
func (c tunnelCore) Start(cfg []byte) error {
	c.t.mu.Lock()
	defer c.t.mu.Unlock()
	return c.t.startCore(cfg)
}

// Select also keeps the pick for a restart of the tunnel's own (Restart).
func (c tunnelCore) Select(group, member string) error {
	c.t.mu.Lock()
	defer c.t.mu.Unlock()
	if err := c.Core.Select(group, member); err != nil {
		return err
	}
	if c.t.pick == nil {
		c.t.pick = map[string]string{}
	}
	c.t.pick[group] = member
	return nil
}

var _ core.Core = tunnelCore{}
