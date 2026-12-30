package singbox

import (
	"context"
	"io"
	"net"
	"sync"
	"sync/atomic"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/adapter/outbound"
	"github.com/sagernet/sing-box/common/urltest"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/protocol/group"
	E "github.com/sagernet/sing/common/exceptions"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/service"
	"github.com/sagernet/sing/service/pause"
)

// sing-box's url-test group uses its first member when no member has a
// passing result, whether that member works or not, and tests again only
// at its next interval, which an imported group may set to an hour. Two
// things bring it there while most lines work: a round of tests during an
// outage (the network was down, the computer woke up), and a test URL
// that no longer answers, which many subscriptions carry; then every
// round ends that way.
//
// urlTest is that group with two additions:
//
//   - while no member has a passing result, a connection through the group
//     has it test again, at most every retestEvery;
//   - when every member fails the group's URL, they are tested against
//     Linker's (fallback_url), and if one passes, the group tests with
//     that URL from then on. Should every member fail that one later, the
//     group's own is tried again.
var (
	retestEvery = 30 * time.Second
	// retestFirst after the group starts: its first round is still
	// running before that.
	retestFirst = 5 * time.Second
	// nestedPickEvery: see urlTest.Selected.
	nestedPickEvery = 5 * time.Second
)

type urlTestOptions struct {
	option.URLTestOutboundOptions
	// FallbackURL is tested when every member fails URL; empty: none.
	FallbackURL string `json:"fallback_url,omitempty"`
}

type urlTest struct {
	outbound.Adapter
	ctx     context.Context
	router  adapter.Router
	logger  log.ContextLogger
	manager adapter.OutboundManager
	history *urltest.HistoryStorage
	pause   pause.Manager
	opt     urlTestOptions

	cur atomic.Pointer[urlTestRun]

	mu        sync.Mutex
	members   []adapter.Outbound
	next      time.Time // no retest before
	retesting bool
	closed    bool

	// nested: a member of another url-test group.
	nested atomic.Bool
	picked atomic.Int64 // when Selected last chose again (unix ns)
}

// urlTestRun is sing-box's group, testing with one URL.
type urlTestRun struct {
	g      *group.URLTest
	link   string
	scope  *adapter.Scope
	cancel context.CancelFunc
}

var (
	_ adapter.URLTestGroup            = (*urlTest)(nil)
	_ adapter.InterfaceUpdateListener = (*urlTest)(nil)
	_ adapter.Referrer                = (*urlTest)(nil)
)

func newURLTest(ctx context.Context, router adapter.Router, logger log.ContextLogger, tag string, opt urlTestOptions) (adapter.Outbound, error) {
	u := &urlTest{
		Adapter: outbound.NewAdapter(C.TypeURLTest, tag, []string{N.NetworkTCP, N.NetworkUDP}, opt.Outbounds),
		ctx:     ctx,
		router:  router,
		logger:  logger,
		manager: service.FromContext[adapter.OutboundManager](ctx),
		pause:   service.FromContext[pause.Manager](ctx),
		opt:     opt,
	}
	run, err := u.build(opt.URL)
	if err != nil {
		return nil, err
	}
	u.cur.Store(run)
	return u, nil
}

// build makes sing-box's group testing with link. Its context ends with
// it, so that tests cut short by close leave the results alone.
func (u *urlTest) build(link string) (*urlTestRun, error) {
	ctx, cancel := context.WithCancel(u.ctx)
	o := u.opt.URLTestOutboundOptions
	o.URL = link
	ob, err := group.NewURLTest(ctx, u.router, u.logger, u.Tag(), o)
	if err != nil {
		cancel()
		return nil, err
	}
	return &urlTestRun{g: ob.(*group.URLTest), link: link, scope: adapter.NewScope(ctx, u.logger), cancel: cancel}, nil
}

func (r *urlTestRun) close() {
	r.cancel()
	_ = r.scope.Close()
}

func (u *urlTest) Start(stage adapter.StartStage, scope *adapter.Scope) error {
	run := u.cur.Load()
	switch stage {
	case adapter.StartStateStart:
		for i, tag := range u.opt.Outbounds {
			ob, ok := u.manager.Outbound(tag)
			if !ok {
				return E.New("outbound ", i, " not found: ", tag)
			}
			if in, ok := ob.(*urlTest); ok {
				in.nested.Store(true)
			}
			u.members = append(u.members, ob)
		}
		u.history = service.PtrFromContext[urltest.HistoryStorage](u.ctx)
	case adapter.StartStateStarted:
		u.mu.Lock()
		u.next = time.Now().Add(retestFirst)
		u.mu.Unlock()
		scope.Add(func() error {
			u.mu.Lock()
			u.closed = true
			run := u.cur.Load()
			u.mu.Unlock()
			run.close()
			return nil
		})
	}
	return run.g.Start(stage, run.scope)
}

// passes says whether the member in use has a passing result.
func (u *urlTest) passes() bool {
	ob := u.cur.Load().g.Selected(N.NetworkTCP)
	return ob != nil && u.history.LoadURLTestHistory(group.RealTag(ob, N.NetworkTCP)) != nil
}

// used is called for each connection through the group.
func (u *urlTest) used() {
	if u.passes() {
		return
	}
	if u.pause != nil && u.pause.IsPaused() {
		return
	}
	u.mu.Lock()
	defer u.mu.Unlock()
	if u.closed || u.retesting || time.Now().Before(u.next) {
		return
	}
	u.retesting = true
	go u.retest()
}

func (u *urlTest) retest() {
	defer func() {
		u.mu.Lock()
		u.retesting = false
		u.next = time.Now().Add(retestEvery)
		u.mu.Unlock()
	}()
	run := u.cur.Load()
	link := run.link
	ok := u.test(run, link)
	if !ok && u.opt.FallbackURL != "" {
		if link = u.opt.FallbackURL; run.link == link {
			link = u.opt.URL
		}
		if link != run.link {
			ok = u.test(run, link)
		}
	}
	if ok && link != run.link {
		u.use(run, link)
	}
}

// test tests the members against link, true when one passes. The first
// that passes is used at once, the fastest when all are done. It is run's
// group that moves, even when it is about to be replaced: it closes the
// connections still open through the failed member.
func (u *urlTest) test(run *urlTestRun, link string) bool {
	ctx := run.scope.Context()
	leaves := u.leaves(u.members, map[string]bool{})
	type result struct {
		tag string
		ms  uint16
		err error
	}
	results := make(chan result, len(leaves))
	slots := make(chan struct{}, smartCheckParallel)
	for _, ob := range leaves {
		go func() {
			slots <- struct{}{}
			defer func() { <-slots }()
			tctx, cancel := context.WithTimeout(ctx, fallbackDefaultTimeout)
			defer cancel()
			ms, err := urltest.URLTest(tctx, link, ob)
			results <- result{ob.Tag(), ms, err}
		}()
	}
	ok := false
	for range leaves {
		r := <-results
		if ctx.Err() != nil {
			return false // closed: the failures say nothing about the members
		}
		if r.err != nil {
			u.history.DeleteURLTestHistory(r.tag)
			continue
		}
		u.history.StoreURLTestHistory(r.tag, &adapter.URLTestHistory{Time: time.Now(), Delay: r.ms})
		if !ok {
			ok = true
			run.g.PerformUpdateCheck()
		}
	}
	if ok {
		run.g.PerformUpdateCheck()
	}
	return ok
}

// leaves are the outbounds tests go through: members, and the members of
// sing-box's groups among them.
func (u *urlTest) leaves(members []adapter.Outbound, seen map[string]bool) []adapter.Outbound {
	var out []adapter.Outbound
	for _, ob := range members {
		if seen[ob.Tag()] {
			continue
		}
		seen[ob.Tag()] = true
		g, ok := ob.(adapter.OutboundGroup)
		if !ok {
			out = append(out, ob)
			continue
		}
		var in []adapter.Outbound
		for _, tag := range g.All() {
			if m, ok := u.manager.Outbound(tag); ok {
				in = append(in, m)
			}
		}
		out = append(out, u.leaves(in, seen)...)
	}
	return out
}

// use replaces old with a group testing with link.
func (u *urlTest) use(old *urlTestRun, link string) {
	run, err := u.build(link)
	if err == nil {
		err = run.g.Start(adapter.StartStateStart, run.scope)
	}
	if err != nil {
		if run != nil {
			run.close()
		}
		u.logger.Error("test with another URL: ", err)
		return
	}
	u.mu.Lock()
	defer u.mu.Unlock()
	if u.closed {
		run.close()
		return
	}
	old.close()
	run.g.PerformUpdateCheck() // picks from the results just stored
	if err := run.g.Start(adapter.StartStateStarted, run.scope); err != nil {
		u.logger.Error("test with another URL: ", err)
	}
	u.cur.Store(run)
	if link == u.opt.FallbackURL {
		u.logger.Warn("every member fails this group's test URL; testing with Linker's instead")
	} else {
		u.logger.Info("testing with this group's test URL again")
	}
}

func (u *urlTest) All() []string { return u.opt.Outbounds }

// Selected is the member in use. sing-box's url-test groups test the
// url-test groups inside them as groups, which then choose again; it does
// not know this type and tests their members instead. So a nested group
// chooses again here, from the same results: at once when its member has
// no passing one, or the outer group would take the whole group for
// failed, else at most every nestedPickEvery.
func (u *urlTest) Selected(network string) adapter.Outbound {
	run := u.cur.Load()
	if u.nested.Load() {
		now, last := time.Now().UnixNano(), u.picked.Load()
		if now-last >= int64(nestedPickEvery) && u.picked.CompareAndSwap(last, now) || !u.passes() {
			run.g.PerformUpdateCheck()
		}
	}
	return run.g.Selected(network)
}

func (u *urlTest) AttachConnection(closer io.Closer) func() {
	u.used()
	return u.cur.Load().g.AttachConnection(closer)
}

func (u *urlTest) References() ([]string, []string) { return u.cur.Load().g.References() }

func (u *urlTest) URLTest(ctx context.Context) (map[string]uint16, error) {
	return u.cur.Load().g.URLTest(ctx)
}

func (u *urlTest) PerformUpdateCheck() { u.cur.Load().g.PerformUpdateCheck() }

func (u *urlTest) InterfaceUpdated(ctx context.Context) { u.cur.Load().g.InterfaceUpdated(ctx) }

func (u *urlTest) DialContext(ctx context.Context, network string, dest M.Socksaddr) (net.Conn, error) {
	u.used()
	return u.cur.Load().g.DialContext(ctx, network, dest)
}

func (u *urlTest) ListenPacket(ctx context.Context, dest M.Socksaddr) (net.PacketConn, error) {
	u.used()
	return u.cur.Load().g.ListenPacket(ctx, dest)
}
