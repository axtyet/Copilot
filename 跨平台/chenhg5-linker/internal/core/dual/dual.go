// Package dual switches between two cores: the in-process one for normal
// use, and one in the Linker Helper for enhanced mode (which needs
// administrator rights). Only one runs at a time; switching stops the other
// first, since both would listen on the same proxy port.
package dual

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"net"
	"net/netip"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/chenhg5/linker/internal/core"
)

// Remote is the helper side: a core that can say whether it is reachable.
type Remote interface {
	core.Core
	Ping(ctx context.Context) error
}

// ErrNoHelper means enhanced mode was asked for but the helper does not answer.
var ErrNoHelper = errors.New("the Linker Helper is not running")

// Core is a core.Core (and Stats, Fetcher, Downloader) over Local and Remote.
type Core struct {
	Local  core.Core
	Remote Remote // nil: enhanced mode is not available here

	mu       sync.Mutex
	remote   bool
	switched time.Time // when UseRemote last changed cores
	sink     func(core.LogLine)
	polling  bool   // pollLogs runs
	logLevel string // asked of the helper's log ("" until set: all it keeps)
}

// New returns a Core that starts in normal (local) mode.
func New(local core.Core, remote Remote) *Core { return &Core{Local: local, Remote: remote} }

// UseRemote picks the core the next Start runs on, stopping the other one
// if it runs. Asking for the helper fails with ErrNoHelper when it does not
// answer; the current core is left alone then.
func (d *Core) UseRemote(on bool) error {
	d.mu.Lock()
	defer d.mu.Unlock()
	if on == d.remote {
		return nil
	}
	if on {
		if d.Remote == nil {
			return ErrNoHelper
		}
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		err := d.Remote.Ping(ctx)
		cancel()
		if err != nil {
			return ErrNoHelper
		}
		if d.Local.Running() {
			if err := d.Local.Stop(); err != nil {
				return err
			}
		}
	} else if d.Remote != nil {
		// Stop it whatever it reports: stopping a stopped core is a no-op,
		// and a core left running would keep its ports.
		if err := d.Remote.Stop(); err != nil {
			return err
		}
	}
	d.remote = on
	d.switched = time.Now()
	return nil
}

// HelperRunning reports whether the helper runs a core now (whichever core
// is current here): one left running for an update can be taken over.
func (d *Core) HelperRunning() bool {
	return d.Remote != nil && d.Remote.Running()
}

// Remoted reports whether the helper's core is the current one.
func (d *Core) Remoted() bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.remote
}

// HelperFeatures are what the helper can do (core.HelperFeatures).
func (d *Core) HelperFeatures() []string {
	if v, ok := d.Remote.(interface{ HelperFeatures() []string }); ok {
		return v.HelperFeatures()
	}
	return nil
}

// HelperRevision is the revision of the helper (internal/helperrev; ""
// when it does not answer or predates revisions).
func (d *Core) HelperRevision() string {
	if v, ok := d.Remote.(interface{ HelperRevision() string }); ok {
		return v.HelperRevision()
	}
	return ""
}

// HelperLogs returns the ends of the Linker Helper's own logs; ErrNoHelper
// where there is no Helper that keeps any (the Windows app runs its
// privileged core in its own process).
func (d *Core) HelperLogs(ctx context.Context) (core.HelperLogs, error) {
	if r, ok := d.Remote.(core.HelperLogReader); ok {
		return r.HelperLogs(ctx)
	}
	return core.HelperLogs{}, ErrNoHelper
}

// SetSystemProxy asks the Linker Helper to set or clear the system proxy,
// whichever core is in use.
func (d *Core) SetSystemProxy(ctx context.Context, on bool, host string, port int) error {
	if r, ok := d.Remote.(core.SystemProxySetter); ok {
		return r.SetSystemProxy(ctx, on, host, port)
	}
	return ErrNoHelper
}

// HelperReady reports whether the helper answers now.
func (d *Core) HelperReady(ctx context.Context) bool {
	return d.Remote != nil && d.Remote.Ping(ctx) == nil
}

func (d *Core) cur() core.Core {
	c, _ := d.current()
	return c
}

// current is the current core, and whether it is the Helper's.
func (d *Core) current() (core.Core, bool) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.remote && d.Remote != nil {
		return d.Remote, true
	}
	return d.Local, false
}

func (d *Core) Name() string              { return d.cur().Name() }
func (d *Core) Version() string           { return d.Local.Version() }
func (d *Core) Check(config []byte) error { return d.Local.Check(config) }

// CheckRules implements core.RuleChecker when the local core does: both
// cores run the same sing-box, so they name rules alike.
func (d *Core) CheckRules(config []byte) ([]string, error) {
	if rc, ok := d.Local.(core.RuleChecker); ok {
		return rc.CheckRules(config)
	}
	return nil, d.Local.Check(config)
}

// SwitchRetry is how long Start keeps trying a busy address right after a
// switch. Connections the other core closed linger (TIME_WAIT, about 30
// seconds on macOS), and macOS does not let another user bind a port
// root's lingering connections still use, so a port the helper's core
// served (the proxy port, say) can stay busy that long.
var SwitchRetry = 45 * time.Second

// HelperRestartWait is how long a start on the Linker Helper waits for a
// Helper that is not there to come back. While it restarts (into a new
// build after an app update, or launchd starting it again) its socket is
// there with nothing listening, or not there at all, for a few seconds.
var HelperRestartWait = 20 * time.Second

// ErrHelperRestarting begins the error of a start given up on after
// HelperRestartWait.
var ErrHelperRestarting = errors.New("the Linker Helper is restarting; try again in a moment")

// Start runs config on the current core, retrying a busy address for up
// to SwitchRetry right after a switch, and waiting for a restarting
// Helper (see startLoop).
func (d *Core) Start(config []byte) error {
	return d.startLoop(func(c core.Core) error { return c.Start(config) })
}

// StartForwarding implements core.ForwardingStarter on the Helper's core;
// on the local core it starts config and says forwarding is not the
// Helper's to do ("local").
func (d *Core) StartForwarding(config []byte, forward bool) (string, error) {
	if _, ok := d.cur().(core.ForwardingStarter); !ok {
		return "local", d.Start(config)
	}
	fw := "local"
	err := d.startLoop(func(c core.Core) (err error) {
		if f, ok := c.(core.ForwardingStarter); ok {
			fw, err = f.StartForwarding(config, forward)
			return err
		}
		fw = "local"
		return c.Start(config)
	})
	return fw, err
}

// startLoop runs start on the current core, and again while it fails:
//   - on an address still busy, up to SwitchRetry after a switch;
//   - on the Helper's core, while the Helper refuses the connection or its
//     socket is not there (helperAway), up to HelperRestartWait, with a
//     short backoff. A start right after an app update meets the Helper
//     restarting into the new build. That is safe to repeat: the
//     connection failed, so the Helper never had the request. An answer
//     from the Helper, an error included, is not tried again.
func (d *Core) startLoop(start func(core.Core) error) error {
	c, remote := d.current()
	err := start(c)
	d.mu.Lock()
	busyUntil := d.switched.Add(SwitchRetry)
	d.mu.Unlock()
	var awayUntil time.Time
	wait := 100 * time.Millisecond
	for err != nil {
		switch {
		case busy(err) && time.Now().Before(busyUntil):
			time.Sleep(500 * time.Millisecond)
		case remote && helperAway(err):
			if awayUntil.IsZero() {
				awayUntil = time.Now().Add(HelperRestartWait)
				log.Printf("linkerd: the Linker Helper is not answering (%v); waiting up to %s for it to come back", err, HelperRestartWait)
			}
			if time.Until(awayUntil) < wait {
				return fmt.Errorf("%w (%w)", ErrHelperRestarting, err)
			}
			time.Sleep(wait)
			wait = min(wait*2, time.Second)
		default:
			return err
		}
		c, remote = d.current() // the core in use now, should it have changed
		err = start(c)
	}
	return nil
}

// helperAway reports whether err is a connection to the Helper that could
// not be made because nothing listens on its socket or the socket is not
// there: the Helper is between processes. Its answers are not, nor any
// other network error.
func helperAway(err error) bool {
	var oe *net.OpError
	if !errors.As(err, &oe) || oe.Op != "dial" {
		return false
	}
	return errors.Is(err, syscall.ECONNREFUSED) || errors.Is(err, fs.ErrNotExist)
}

func busy(err error) bool {
	s := err.Error()
	return strings.Contains(s, "address already in use") || strings.Contains(s, "Only one usage of each socket address")
}
func (d *Core) Stop() error                        { return d.cur().Stop() }
func (d *Core) Running() bool                      { return d.cur().Running() }
func (d *Core) Groups() ([]core.GroupState, error) { return d.cur().Groups() }

// URLTestAlive implements core.URLTestHistory when the core in use does.
func (d *Core) URLTestAlive(tag string) (alive, known bool) {
	if h, ok := d.cur().(core.URLTestHistory); ok {
		return h.URLTestAlive(tag)
	}
	return false, false
}
func (d *Core) Select(group, member string) error { return d.cur().Select(group, member) }

// ProbeGroup implements core.GroupProber when the core in use does.
func (d *Core) ProbeGroup(ctx context.Context, group, dest string, dryRun bool) (core.GroupProbe, error) {
	if p, ok := d.cur().(core.GroupProber); ok {
		return p.ProbeGroup(ctx, group, dest, dryRun)
	}
	return core.GroupProbe{}, errors.New("this core cannot probe groups")
}

func (d *Core) Test(ctx context.Context, names []string, url string, timeout time.Duration) ([]core.Delay, error) {
	return d.cur().Test(ctx, names, url, timeout)
}

func (d *Core) Totals() (int64, int64, error) {
	if s, ok := d.cur().(core.Stats); ok {
		return s.Totals()
	}
	return 0, 0, core.ErrNotRunning
}

func (d *Core) Connections() ([]core.Connection, error) {
	if s, ok := d.cur().(core.Stats); ok {
		return s.Connections()
	}
	return nil, core.ErrNotRunning
}

// ConnectionCount implements core.ConnCounter for the current core.
func (d *Core) ConnectionCount() (int, error) {
	if cc, ok := d.cur().(core.ConnCounter); ok {
		return cc.ConnectionCount()
	}
	list, err := d.Connections()
	return len(list), err
}

// ClosedConnections implements core.History for the current core. Each
// core numbers its own cursor; one from the other core gets everything the
// current one remembers.
func (d *Core) ClosedConnections(since uint64) ([]core.Connection, uint64, error) {
	if h, ok := d.cur().(core.History); ok {
		return h.ClosedConnections(since)
	}
	return nil, since, core.ErrNotRunning
}

// ResetNetwork implements core.NetworkResetter for the current core. A core
// that cannot (the Linker Helper's) closes every connection instead: the
// part that matters most after a sleep.
func (d *Core) ResetNetwork() error {
	cur := d.cur()
	if r, ok := cur.(core.NetworkResetter); ok {
		return r.ResetNetwork()
	}
	if s, ok := cur.(core.Stats); ok {
		return s.CloseConnection("")
	}
	return core.ErrNotRunning
}

func (d *Core) CloseConnection(id string) error {
	if s, ok := d.cur().(core.Stats); ok {
		return s.CloseConnection(id)
	}
	return core.ErrNotRunning
}

func (d *Core) Fetch(ctx context.Context, outbound, url string) ([]byte, error) {
	if f, ok := d.cur().(core.Fetcher); ok {
		return f.Fetch(ctx, outbound, url)
	}
	return nil, errors.New("this core cannot fetch")
}

// Probe implements core.Prober on the core in use.
func (d *Core) Probe(ctx context.Context, outbound string, req core.ProbeRequest) (core.ProbeResponse, error) {
	if p, ok := d.cur().(core.Prober); ok {
		return p.Probe(ctx, outbound, req)
	}
	return core.ProbeResponse{}, errors.New("this core cannot check services")
}

func (d *Core) Download(ctx context.Context, outbound, url string, max int64) (int64, time.Duration, error) {
	if f, ok := d.cur().(core.Downloader); ok {
		return f.Download(ctx, outbound, url, max)
	}
	return 0, 0, errors.New("this core cannot measure downloads")
}

// LookupDirect implements core.DirectLookup on the core in use.
func (d *Core) LookupDirect(ctx context.Context, name string) ([]netip.Addr, error) {
	if r, ok := d.cur().(core.DirectLookup); ok {
		return r.LookupDirect(ctx, name)
	}
	return nil, errors.New("this core cannot look names up directly")
}

// QueryDNS implements core.DNSResolver on the core in use.
func (d *Core) QueryDNS(ctx context.Context, name, qtype string) (*core.DNSResponse, error) {
	if r, ok := d.cur().(core.DNSResolver); ok {
		return r.QueryDNS(ctx, name, qtype)
	}
	return nil, errors.New("this core cannot answer DNS queries")
}

// PerfSamples implements core.PerfSampler: the samples of the process the
// core in use runs in (the Helper's, in enhanced mode).
func (d *Core) PerfSamples() (core.PerfSamples, error) {
	if p, ok := d.cur().(core.PerfSampler); ok {
		return p.PerfSamples()
	}
	return core.PerfSamples{}, core.ErrTooOld
}

// CheckPath implements core.PathChecker, in the core in use.
func (d *Core) CheckPath(ctx context.Context, req core.PathCheck) (core.PathTiming, error) {
	if p, ok := d.cur().(core.PathChecker); ok {
		return p.CheckPath(ctx, req)
	}
	return core.PathTiming{}, core.ErrTooOld
}

// DNSHealth implements core.DNSHealthReporter on the core in use.
func (d *Core) DNSHealth() (core.DNSHealth, error) {
	if r, ok := d.cur().(core.DNSHealthReporter); ok {
		return r.DNSHealth()
	}
	return core.DNSHealth{}, nil
}

// NetworkState remains readable after stopping enhanced mode.
func (d *Core) NetworkState() (json.RawMessage, error) {
	if n, ok := d.Remote.(interface {
		NetworkState() (json.RawMessage, error)
	}); ok {
		return n.NetworkState()
	}
	return nil, errors.New("helper has no network change report")
}

var (
	_ core.Stats   = (*Core)(nil)
	_ core.History = (*Core)(nil)
)
