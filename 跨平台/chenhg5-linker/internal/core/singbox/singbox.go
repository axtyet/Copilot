// Package singbox embeds sing-box as Linker's proxy core.
//
// Protocol support depends on build tags (see Makefile TAGS): QUIC-based
// protocols (Hysteria2, TUIC) need with_quic, uTLS and REALITY need
// with_utls, the TUN stack needs with_gvisor.
package singbox

import (
	"bytes"
	"context"
	"fmt"
	"maps"

	"github.com/sagernet/sing-box/common/trafficcontrol"
	"sync"
	"sync/atomic"
	"time"

	"github.com/gofrs/uuid/v5"
	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/urltest"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/protocol/group"
	"github.com/sagernet/sing/common/json"
	"github.com/sagernet/sing/service"

	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/neighbor"
)

// Core runs sing-box in-process.
type Core struct {
	mu sync.Mutex
	// perf samples this process while a box runs (perf.go); dnsTimes
	// collects the real DNS lookups' times for it.
	perfOnce sync.Once
	perf     *core.PerfRecorder
	dnsTimes *core.DNSTimer
	box      *box.Box
	// tunRelease drops this core's hold on the computer-wide enhanced
	// mode mark (tunmark), while a box with a TUN inbound runs.
	tunRelease func()
	// oneWayStop removes the table for one-way TCP (oneway.go) that this
	// core wrote, while a box runs.
	oneWayStop func()
	// pending is the box CheckRules built last, for Start (prepared).
	pmu     sync.Mutex
	pending *prepared
	cancel  context.CancelFunc
	ctrl    *controller
	// totals counts bytes in process, so the once-a-second traffic sample
	// does not fetch and decode every connection over the clash API.
	totals *trafficcontrol.Manager
	closed *closedLog   // numbers totals' closed connections (ClosedConnections)
	notes  *connNotes   // failure reasons and direct destinations (noteTracker)
	owner  *ownerLookup // apps looked up after routing (noteTracker), or nil
	ctx    context.Context
	// platform, when set, is the host's platform interface (the iOS
	// Packet Tunnel): it opens the TUN interface and watches the default
	// network for the core.
	platform adapter.PlatformInterface
	// sink receives the core's log lines (SetLogSink).
	sink atomic.Pointer[func(core.LogLine)]
	// logRank is the least important log level passed to sink.
	logRank atomic.Int32
	// limits are the listeners' speed limits (limit.go); runConfig is the
	// running config without them (canonical), so a config that changes only the
	// limits keeps the box and its connections.
	limits    *limits
	runConfig []byte
	runLimits map[string]core.Limit
	// probeTest is set by tests only (probe.go).
	probeTest *probeHook
}

var _ core.Core = (*Core)(nil)

// New returns a stopped core.
func New() *Core { return &Core{} }

// NewWithPlatform returns a stopped core whose TUN interface and network
// monitoring come from p, as on iOS, where only the Network Extension
// may create the interface.
func NewWithPlatform(p adapter.PlatformInterface) *Core { return &Core{platform: p} }

// Name implements core.Core.
func (c *Core) Name() string { return "sing-box" }

// Version implements core.Core.
func (c *Core) Version() string { return C.Version }

func parse(ctx context.Context, config []byte) (option.Options, error) {
	config, _, err := splitLimits(config)
	if err != nil {
		return option.Options{}, err
	}
	opts, err := json.UnmarshalExtendedContext[option.Options](ctx, config)
	if err != nil {
		return option.Options{}, fmt.Errorf("sing-box config: %w", err)
	}
	return opts, nil
}

// Check implements core.Core: it parses the config and builds (but does
// not start) a box, which catches unknown fields and bad references.
func (c *Core) Check(config []byte) error {
	_, err := c.CheckRules(config)
	return err
}

// CheckRules implements core.RuleChecker: Check, and the text of each
// route rule as Connections reports it (cleanRule).
//
// On a desktop or the Helper (no platform interface), the box it built is
// kept for a moment (prepared), and a Start of the same config right after
// starts that box instead of building it again: with a large profile,
// building is most of the time a start takes. A check of another config,
// or preparedTTL without a start, closes it.
func (c *Core) CheckRules(config []byte) ([]string, error) {
	rest, _, err := splitLimits(config)
	if err != nil {
		return nil, err
	}
	keep := c.platform == nil
	var key []byte
	if keep {
		key = canonical(rest)
		if names, ok := c.preparedNames(key); ok {
			return names, nil
		}
	}
	ctx, cancel := context.WithCancel(c.baseContext())
	opts, err := json.UnmarshalExtendedContext[option.Options](ctx, rest)
	if err != nil {
		cancel()
		return nil, fmt.Errorf("sing-box config: %w", err)
	}
	b, err := box.New(box.Options{Options: opts, Context: ctx})
	if err != nil {
		cancel()
		return nil, fmt.Errorf("sing-box: %w", err)
	}
	// The device rule (bindDeviceIdentity) wraps the first rule and
	// names it as the rule it wraps.
	var names []string
	for _, r := range b.Router().Rules() {
		names = append(names, cleanRule(r.String()))
	}
	if keep {
		c.prepare(&prepared{key: key, box: b, ctx: ctx, cancel: cancel, opts: opts, names: names})
		return names, nil
	}
	if err := discard(ctx, b, cancel); err != nil {
		return nil, err
	}
	return names, nil
}

// preparedTTL is how long a checked box waits for its Start.
var preparedTTL = 30 * time.Second

// prepared is a checked box, built and not started (CheckRules).
type prepared struct {
	key    []byte // canonical config without limits
	box    *box.Box
	ctx    context.Context
	cancel context.CancelFunc
	opts   option.Options
	names  []string
	timer  *time.Timer
}

// prepare keeps p for a Start of the same config, closing the box kept
// before it.
func (c *Core) prepare(p *prepared) {
	c.pmu.Lock()
	old := c.pending
	c.pending = p
	p.timer = time.AfterFunc(preparedTTL, func() {
		c.pmu.Lock()
		mine := c.pending == p
		if mine {
			c.pending = nil
		}
		c.pmu.Unlock()
		if mine {
			_ = discard(p.ctx, p.box, p.cancel)
		}
	})
	c.pmu.Unlock()
	if old != nil {
		old.timer.Stop()
		_ = discard(old.ctx, old.box, old.cancel)
	}
}

// preparedNames is the rule names of the kept box when it was built from
// the config key.
func (c *Core) preparedNames(key []byte) ([]string, bool) {
	c.pmu.Lock()
	defer c.pmu.Unlock()
	if c.pending == nil || !bytes.Equal(c.pending.key, key) {
		return nil, false
	}
	c.pending.timer.Reset(preparedTTL)
	return c.pending.names, true
}

// takePrepared hands the kept box to Start when it was built from the
// config key; any other kept box is closed.
func (c *Core) takePrepared(key []byte) *prepared {
	c.pmu.Lock()
	p := c.pending
	c.pending = nil
	c.pmu.Unlock()
	if p == nil {
		return nil
	}
	p.timer.Stop()
	if !bytes.Equal(p.key, key) {
		_ = discard(p.ctx, p.box, p.cancel)
		return nil
	}
	return p
}

// discard closes a box that was built and never started.
//
// A WireGuard endpoint (sing-box's, or Linker's AmneziaWG one) builds its
// network stack when created but registers the stack's cleanup only when
// it starts, and such a box never starts: run just that registration and
// clean up, or every check of such a config leaks a stack and its
// goroutines.
func discard(ctx context.Context, b *box.Box, cancel context.CancelFunc) error {
	defer cancel()
	scope := adapter.NewScope(ctx, log.NewNOPFactory().Logger())
	for _, e := range b.Endpoint().Endpoints() {
		if t := e.Type(); t == C.TypeWireGuard || t == core.TypeAmneziaWG {
			_ = e.Start(adapter.StartStateInitialize, scope)
		}
	}
	err := b.Close()
	_ = scope.Close()
	return err
}

// baseContext is the box context, with the platform interface when the
// core has one. Check uses it too: without a platform, sing-box watches the
// network itself, through a netlink socket that Android does not allow apps
// to open, so even checking a config would fail there.
func (c *Core) baseContext() context.Context {
	local, _ := c.platform.(LocalDNS)
	ctx := boxContext(core.WithDNSTimer(context.Background(), c.dnsTimer()), local)
	if c.platform != nil {
		ctx = service.ContextWith[adapter.PlatformInterface](ctx, c.platform)
	}
	return ctx
}

// Start implements core.Core.
func (c *Core) Start(config []byte) error {
	defer c.syncPerf()
	rest, lims, err := splitLimits(config)
	if err != nil {
		return err
	}
	same := canonical(rest)
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.limits == nil {
		c.limits = newLimits()
	}
	if c.box != nil && bytes.Equal(same, c.runConfig) && !maps.Equal(lims, c.runLimits) {
		// Only the limits changed: open connections keep going, at the
		// new rates. The same config with the same limits still restarts:
		// it is how Linker starts afresh after a network change.
		c.limits.setAll(lims)
		c.runLimits = lims
		return nil
	}
	prev, prevLims := c.runConfig, c.runLimits
	err = c.startLocked(rest, same, lims)
	if err == nil || prev == nil || c.box != nil {
		return err
	}
	// The new config failed after the running one was stopped (its
	// listeners had to be released first). Start the one that ran, so a
	// failed reload does not leave the system proxy, or a TUN, pointing
	// at a core that is gone. The error still says what failed.
	if rerr := c.startLocked(prev, prev, prevLims); rerr != nil {
		return fmt.Errorf("%w; the previous config did not start again either: %v", err, rerr)
	}
	return fmt.Errorf("%w (the previous config runs again)", err)
}

// startLocked replaces the running box with one running rest (canonically
// same) and the listeners' limits lims. When it fails, the box that ran
// is still running only if the config could not be read; otherwise none
// is. c.mu is held.
func (c *Core) startLocked(rest, same []byte, lims map[string]core.Limit) error {
	var (
		err    error
		ctx    context.Context
		cancel context.CancelFunc
		opts   option.Options
		b      *box.Box
	)
	// release drops the enhanced mode mark taken for the new box, unless
	// the box starts and keeps it.
	release := func() {}
	defer func() {
		if release != nil {
			release()
		}
	}()
	if p := c.takePrepared(same); p != nil {
		// Checked just now (CheckRules): start the box that check built.
		// A box binds its ports when it starts, not when it is built.
		if release, err = holdTUN(p.opts); err != nil {
			_ = discard(p.ctx, p.box, p.cancel)
			return err // the running box keeps running
		}
		c.stopLocked()
		ctx, cancel, opts, b = p.ctx, p.cancel, p.opts, p.box
	} else {
		ctx, cancel = context.WithCancel(c.baseContext())
		opts, err = json.UnmarshalExtendedContext[option.Options](ctx, rest)
		if err != nil {
			cancel()
			return fmt.Errorf("sing-box config: %w", err)
		}
		// Before the running box stops: refused, it keeps running.
		if release, err = holdTUN(opts); err != nil {
			cancel()
			return err
		}
		// Listeners must be released before the new box binds the same ports.
		c.stopLocked()
		b, err = box.New(box.Options{Options: opts, Context: ctx})
		if err != nil {
			cancel()
			return fmt.Errorf("sing-box: %w", err)
		}
	}
	// Refusals of public IPv6 (IPv6 off) are recorded as requests. Before
	// bindDeviceIdentity: the first rule binds the device before any rule
	// records it.
	closed := newClosedLog()
	// Desktop and Helper: name the apps sing-box does not look up.
	var owner *ownerLookup
	if c.platform == nil {
		owner = newOwnerLookup(log.NewNOPFactory().Logger(), b.Router().NeedFindProcess)
	}
	recordRefusals(b.Router().Rules(), ipv6OffRules(opts), closed, owner)
	if c.platform != nil {
		bindOwnerRules(b.Router().Rules(), opts, c.platform.UsePlatformConnectionOwnerFinder(), selfUID())
	}
	logLANRefusals(b.Router().Rules(), lanSourceRules(opts), c.lanRefusalLogf)
	if c.platform == nil && opts.Route != nil {
		bindDeviceIdentity(b.Router().Rules(), neighbor.Lookup)
	}
	// The log factory takes the writer after the box is made: passed as
	// box.Options.PlatformLogWriter, it would also turn on the cache file
	// (cache.db in the working directory) and the traffic API.
	if f := service.FromContext[log.Factory](ctx); f != nil {
		f.AttachPlatformWriter(logWriter{c})
	}
	totals := trafficcontrol.NewManager()
	b.Router().AppendTracker(checkAware{totals})
	// After totals: notes why connections failed and where direct ones went.
	notes := newConnNotes()
	b.Router().AppendTracker(checkAware{&noteTracker{notes: notes, owner: owner, open: func(id uuid.UUID) bool { return totals.Connection(id) != nil }}})
	// Last: listeners' speed limits wrap what the others hand on.
	c.limits.setAll(lims)
	b.Router().AppendTracker(checkAware{&limitTracker{limits: c.limits}})
	// Before the box starts to capture.
	oneWayStop := func() {}
	if c.platform == nil {
		oneWayStop = startOneWay(opts, c.lanRefusalLogf)
	}
	if err := b.Start(); err != nil {
		_ = b.Close()
		oneWayStop()
		owner.Close()
		cancel()
		return fmt.Errorf("sing-box start: %w", err)
	}
	c.owner = owner
	c.tunRelease, release = release, func() {}
	c.oneWayStop = oneWayStop
	c.box, c.cancel, c.ctrl, c.totals, c.closed, c.ctx, c.notes = b, cancel, controllerFrom(opts), totals, closed, ctx, notes
	c.runConfig, c.runLimits = same, lims
	if c.platform == nil {
		startKeepHostDNS(ctx, opts)
	}
	return nil
}

// Stop implements core.Core.
func (c *Core) Stop() error {
	defer c.syncPerf()
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.stopLocked()
}

func (c *Core) stopLocked() error {
	if c.box == nil {
		return nil
	}
	err := c.box.Close()
	c.owner.Close()
	c.cancel()
	if c.tunRelease != nil {
		c.tunRelease()
		c.tunRelease = nil
	}
	if c.oneWayStop != nil {
		c.oneWayStop()
		c.oneWayStop = nil
	}
	c.owner = nil
	c.box, c.cancel, c.ctrl, c.runConfig, c.runLimits = nil, nil, nil, nil, nil
	return err
}

// URLTestAlive implements core.URLTestHistory. sing-box keeps a url-test
// result per outbound and drops it when a test fails, so a running url-test
// group's member without a result did not answer its last test.
func (c *Core) URLTestAlive(tag string) (alive, known bool) {
	c.mu.Lock()
	ctx := c.ctx
	running := c.box != nil
	c.mu.Unlock()
	if !running || ctx == nil {
		return false, false
	}
	h := service.PtrFromContext[urltest.HistoryStorage](ctx)
	if h == nil {
		return false, false
	}
	return h.LoadURLTestHistory(tag) != nil, true
}

// Running implements core.Core.
func (c *Core) Running() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.box != nil
}

func (c *Core) running() (*box.Box, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.box == nil {
		return nil, core.ErrNotRunning
	}
	return c.box, nil
}

// Groups implements core.Core.
func (c *Core) Groups() ([]core.GroupState, error) {
	b, err := c.running()
	if err != nil {
		return nil, err
	}
	var out []core.GroupState
	for _, ob := range b.Outbound().Outbounds() {
		if fb, ok := ob.(*fallback); ok {
			st := core.GroupState{Name: ob.Tag(), Type: "fallback", Members: fb.All()}
			if sel := fb.Selected(""); sel != nil {
				st.Selected = sel.Tag()
				st.Now = nowOf(b, sel)
			}
			if u := fb.Unhealthy(); len(u) > 0 {
				st.Unhealthy = u
			}
			out = append(out, st)
			continue
		}
		if sm, ok := ob.(*smart); ok {
			st := core.GroupState{Name: ob.Tag(), Type: "smart", Members: sm.All()}
			if sel := sm.Selected(""); sel != nil {
				st.Selected = sel.Tag()
				st.Now = nowOf(b, sel)
			}
			st.Scores, st.LastSwitch = sm.Scores()
			st.SiteMoves = sm.SiteMoves()
			out = append(out, st)
			continue
		}
		if lb, ok := ob.(*loadBalance); ok {
			st := core.GroupState{Name: ob.Tag(), Type: "load-balance", Strategy: "round-robin", Members: lb.All()}
			if lb.hashing {
				st.Strategy = "consistent-hashing"
			}
			if sel := lb.Selected(""); sel != nil {
				st.Selected = sel.Tag()
				st.Now = nowOf(b, sel)
			}
			out = append(out, st)
			continue
		}
		g, ok := ob.(adapter.OutboundGroup)
		if !ok {
			continue
		}
		st := core.GroupState{Name: ob.Tag(), Members: g.All()}
		switch ob.Type() {
		case C.TypeSelector:
			st.Type = "select"
		case C.TypeURLTest:
			st.Type = "url-test"
		default:
			st.Type = ob.Type()
		}
		if sel := g.Selected(""); sel != nil {
			st.Selected = sel.Tag()
			st.Now = nowOf(b, ob)
		}
		out = append(out, st)
	}
	return out, nil
}

// nowOf is the node a group's traffic goes to now. sing-box's RealTag
// follows its own groups; Linker's fallback, smart and load-balance
// outbounds are plain outbounds to it, so they are followed here (a
// select group over the smart "Auto" reports Auto's node, not "Auto").
func nowOf(b *box.Box, ob adapter.Outbound) string {
	tag := group.RealTag(ob, "")
	for range 8 {
		x, ok := b.Outbound().Outbound(tag)
		if !ok {
			return tag
		}
		var next adapter.Outbound
		switch g := x.(type) {
		case *smart:
			next = g.Selected("")
		case *fallback:
			next = g.Selected("")
		case *loadBalance:
			next = g.Selected("")
		default:
			return tag
		}
		if next == nil {
			return "" // no member yet (a smart group still testing)
		}
		tag = group.RealTag(next, "")
	}
	return tag
}

// Select implements core.Core.
func (c *Core) Select(groupName, member string) error {
	b, err := c.running()
	if err != nil {
		return err
	}
	ob, ok := b.Outbound().Outbound(groupName)
	if !ok {
		return fmt.Errorf("group %q not found", groupName)
	}
	sel, ok := ob.(*group.Selector)
	if !ok {
		return fmt.Errorf("group %q is %s, only select groups can be switched", groupName, ob.Type())
	}
	if !sel.SelectOutbound(member) {
		return fmt.Errorf("group %q has no member %q", groupName, member)
	}
	return nil
}

// Test implements core.Core. Names are tested concurrently.
func (c *Core) Test(ctx context.Context, names []string, url string, timeout time.Duration) ([]core.Delay, error) {
	b, err := c.running()
	if err != nil {
		return nil, err
	}
	out := make([]core.Delay, len(names))
	var wg sync.WaitGroup
	sem := make(chan struct{}, 16)
	for i, name := range names {
		out[i].Name = name
		ob, ok := b.Outbound().Outbound(name)
		if !ok {
			out[i].Error = "not found"
			continue
		}
		wg.Add(1)
		go func(i int, ob adapter.Outbound) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			tctx, cancel := context.WithTimeout(ctx, timeout)
			defer cancel()
			ms, err := urltest.URLTest(tctx, url, ob)
			if err != nil {
				out[i].Error = err.Error()
				return
			}
			// A success reports at least 1 ms: 0 would read as "no result"
			// (and is dropped from JSON by omitempty).
			out[i].MS = max(int(ms), 1)
		}(i, ob)
	}
	wg.Wait()
	c.recordSpeedTest(ctx, b, out)
	return out, nil
}

// ResetNetwork implements core.NetworkResetter: what sing-box does when the
// default interface changes (close every connection, tell the outbounds,
// reset the DNS transports and HTTP clients), and it clears the DNS cache,
// which sing-box keeps across such a change.
func (c *Core) ResetNetwork() error {
	c.mu.Lock()
	b, ctx := c.box, c.ctx
	c.mu.Unlock()
	if b == nil {
		return core.ErrNotRunning
	}
	b.Network().ResetNetwork(ctx)
	if r := service.FromContext[adapter.DNSRouter](ctx); r != nil {
		r.ClearCache()
	}
	return nil
}

// holdTUN takes the computer-wide enhanced mode mark when opts has a TUN
// inbound (tunHold: tunmark on Windows, nothing elsewhere): refused with core.ErrTUNOtherAccount
// while another process, another account's Linker or Helper, runs
// enhanced mode.
func holdTUN(opts option.Options) (func(), error) {
	for _, in := range opts.Inbounds {
		if in.Type == C.TypeTun {
			return tunHold()
		}
	}
	return func() {}, nil
}
