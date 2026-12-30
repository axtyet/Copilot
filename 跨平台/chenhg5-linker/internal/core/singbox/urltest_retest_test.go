package singbox

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"sync/atomic"
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"

	"github.com/chenhg5/linker/internal/compile"
	"github.com/chenhg5/linker/internal/core"
)

// gate forwards to a node's port; while down it refuses what it accepts,
// so the node still "connects" (as a relay in front of a dead node does).
type gate struct {
	port int
	down atomic.Bool
}

func newGate(t *testing.T, to int, down bool) *gate {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	g := &gate{port: l.Addr().(*net.TCPAddr).Port}
	g.down.Store(down)
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				if g.down.Load() {
					return
				}
				d, err := net.Dial("tcp", fmt.Sprintf("127.0.0.1:%d", to))
				if err != nil {
					return
				}
				defer d.Close()
				go func() { _, _ = io.Copy(d, c); _ = d.Close() }()
				_, _ = io.Copy(c, d)
			}()
		}
	}()
	return g
}

type autoBench struct {
	c       *Core
	gates   map[string]*gate
	backend *httptest.Server
	mixed   int
	tests   atomic.Int64 // requests to Linker's test URL
	own     atomic.Int64 // requests to the group's own
	ownDead atomic.Bool  // the group's own URL answers nobody
	// testsDead: nor does Linker's.
	testsDead atomic.Bool
}

// newAutoBench runs Proxy (select) over Auto, a group of type typ over
// first (a dead node, the first member), A and B. inner puts A and B in a
// url-test group of their own.
func newAutoBench(t *testing.T, typ string, ownURL, inner, allDown bool) *autoBench {
	t.Helper()
	if os.Getenv("LINKER_SKIP_E2E") != "" {
		t.Skip("LINKER_SKIP_E2E set")
	}
	oldEvery, oldFirst := retestEvery, retestFirst
	retestEvery, retestFirst = 300*time.Millisecond, 100*time.Millisecond
	b := &autoBench{c: New(), gates: map[string]*gate{}}
	b.backend = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/generate_204":
			b.tests.Add(1)
			if b.testsDead.Load() {
				panic(http.ErrAbortHandler)
			}
			w.WriteHeader(http.StatusNoContent)
		case "/own":
			b.own.Add(1)
			if b.ownDead.Load() {
				panic(http.ErrAbortHandler)
			}
			w.WriteHeader(http.StatusNoContent)
		default:
			_, _ = w.Write([]byte("hello"))
		}
	}))
	t.Cleanup(b.backend.Close)
	proxies := ""
	for _, n := range []string{"first", "A", "B"} {
		p, _ := serverOnFreePort(t, "e2e-secret")
		b.gates[n] = newGate(t, p, allDown || n == "first")
		proxies += fmt.Sprintf("  - {name: %s, type: shadowsocks, server: 127.0.0.1, port: %d, method: aes-128-gcm, password: e2e-secret}\n", n, b.gates[n].port)
	}
	b.mixed = freePort(t)
	members, more, url := "[first, A, B]", "", ""
	if inner {
		members, more = "[first, In]", "  - {name: In, type: url-test, proxies: [A, B], interval: 1h}\n"
	}
	if ownURL {
		url = ", url: " + b.backend.URL + "/own"
		b.ownDead.Store(true)
	}
	if err := b.c.Start(compileProfile(t, fmt.Sprintf(`
mode: rule
listen: 127.0.0.1:%d
test_url: %s/generate_204
dns: {remote: [], direct: [system]}
proxies:
%sgroups:
  - {name: Proxy, type: select, proxies: [Auto, first, A, B]}
  - {name: Auto, type: %s, proxies: %s, interval: 1h%s}
%srules:
  - MATCH,Proxy
`, b.mixed, b.backend.URL, proxies, typ, members, url, more), compile.Options{})); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_ = b.c.Stop()
		retestEvery, retestFirst = oldEvery, oldFirst
	})
	return b
}

func (b *autoBench) using(t *testing.T) string {
	t.Helper()
	groups, err := b.c.Groups()
	if err != nil {
		t.Fatal(err)
	}
	for _, g := range groups {
		if g.Name == "Auto" {
			return g.Now
		}
	}
	t.Fatal("no Auto")
	return ""
}

// works makes requests until one gets through, at most for 10 s.
func (b *autoBench) works(t *testing.T) {
	t.Helper()
	for start := time.Now(); time.Since(start) < 10*time.Second; time.Sleep(50 * time.Millisecond) {
		if body, err := get(t, b.mixed, b.backend.URL); err == nil && body == "hello" {
			return
		}
	}
	t.Fatalf("still on %q after 10 s", b.using(t))
}

var autoTypes = []string{"url-test", "smart"}

// A group's first round of tests ran while the network was down, and its
// interval is an hour: it finds the lines that work again when a
// connection comes, instead of an hour later.
func TestAutoGroupRetestsAfterAnOutage(t *testing.T) {
	for _, typ := range autoTypes {
		t.Run(typ, func(t *testing.T) {
			b := newAutoBench(t, typ, false, false, true)
			_, _ = get(t, b.mixed, b.backend.URL)
			b.gates["A"].down.Store(false)
			b.gates["B"].down.Store(false)
			b.works(t)
			if got := b.using(t); got != "A" && got != "B" {
				t.Fatalf("using %q", got)
			}
			// Once a member works, connections cause no more tests.
			time.Sleep(2 * retestEvery)
			n := b.tests.Load()
			for range 5 {
				_, _ = get(t, b.mixed, b.backend.URL)
				time.Sleep(retestEvery / 2)
			}
			if got := b.tests.Load(); got != n {
				t.Fatalf("%d tests while a member works", got-n)
			}
		})
	}
}

// Nothing works: connections have the group test again, but not each of
// them, and without connections it does not.
func TestAutoGroupRetestsSparingly(t *testing.T) {
	for _, typ := range autoTypes {
		t.Run(typ, func(t *testing.T) {
			b := newAutoBench(t, typ, true, false, false)
			b.gates["B"].down.Store(true) // A alone reaches the test URLs
			b.testsDead.Store(true)
			rounds := func(d time.Duration, connect bool) int64 {
				time.Sleep(2 * retestEvery) // what runs ends
				n := b.own.Load()
				for start := time.Now(); time.Since(start) < d; time.Sleep(5 * time.Millisecond) {
					if connect {
						_, _ = get(t, b.mixed, b.backend.URL)
					}
				}
				return b.own.Load() - n
			}
			if n := rounds(5*retestEvery, false); n != 0 {
				t.Fatalf("%d rounds without a connection", n)
			}
			if n := rounds(10*retestEvery, true); n < 3 || n > 12 {
				t.Fatalf("%d rounds in 10 × retestEvery", n)
			}
		})
	}
}

// The group's own test URL answers nobody: the group tests with Linker's,
// keeps to it at its own checks, and moves off the dead first member.
func TestAutoGroupFallsBackToLinkersTestURL(t *testing.T) {
	for _, typ := range autoTypes {
		t.Run(typ, func(t *testing.T) {
			b := newAutoBench(t, typ, true, false, false)
			b.works(t)
			if got := b.using(t); got != "A" && got != "B" {
				t.Fatalf("using %q", got)
			}
			// The group's own check, forced: it must not undo it.
			time.Sleep(2 * retestEvery)
			own := b.own.Load()
			b.check(t)
			if b.own.Load() != own {
				t.Fatal("tested with the URL that does not answer again")
			}
			if got := b.using(t); got != "A" && got != "B" {
				t.Fatalf("after its own check: using %q", got)
			}
		})
	}
}

// check runs Auto's own check of every member.
func (b *autoBench) check(t *testing.T) {
	t.Helper()
	ob, _ := b.c.box.Outbound().Outbound("Auto")
	if _, err := ob.(interface {
		URLTest(context.Context) (map[string]uint16, error)
	}).URLTest(context.Background()); err != nil {
		t.Fatal(err)
	}
}

// A group's own URL that works is the one used.
func TestAutoGroupKeepsItsOwnTestURL(t *testing.T) {
	for _, typ := range autoTypes {
		t.Run(typ, func(t *testing.T) {
			b := newAutoBench(t, typ, true, false, false)
			b.ownDead.Store(false)
			b.works(t)
			time.Sleep(2 * retestEvery)
			n, own := b.tests.Load(), b.own.Load()
			b.check(t)
			if b.tests.Load() != n || b.own.Load() == own {
				t.Fatalf("Linker's URL: %d requests, the group's own: %d", b.tests.Load()-n, b.own.Load()-own)
			}
		})
	}
}

// A url-test group inside another leaves a line that fails: the outer
// group's checks and a speed test reach it.
func TestNestedURLTestLeavesAFailedLine(t *testing.T) {
	b := newAutoBench(t, "url-test", false, true, false)
	b.works(t)
	was := b.using(t)
	other := map[string]string{"A": "B", "B": "A"}[was]
	if other == "" {
		t.Fatalf("using %q", was)
	}
	b.gates[was].down.Store(true)
	b.check(t) // the outer group's own
	if got := b.using(t); got != other {
		t.Fatalf("using %q, want %q", got, other)
	}
	b.gates[was].down.Store(false)
	b.gates[other].down.Store(true)
	if _, err := b.c.Test(core.UserTest(context.Background()), []string{"first", "A", "B"}, b.backend.URL+"/generate_204", 2*time.Second); err != nil {
		t.Fatal(err)
	}
	if got := b.using(t); got != was {
		t.Fatalf("after a speed test: using %q, want %q", got, was)
	}
}

// A smart group leaves a member whose health check failed even when the
// member's server still accepts connections: only a reply, or a check that
// passes, brings it back.
func TestSmartFailedCheckOutlastsADial(t *testing.T) {
	g := newTestSmart(t, newDestMember("first", fast), newDestMember("A", fast))
	now := g.now()
	g.mu.Lock()
	g.cur = 0
	g.hist[0].add(smartResult{at: now, test: true})
	g.hist[0].add(smartResult{at: now, ok: true, ms: 1, dialed: true})
	g.hist[1].add(smartResult{at: now, ok: true, ms: 50, test: true})
	g.decideLocked(now)
	if g.cur != 1 {
		t.Errorf("stays on %s after its check failed", g.tags[g.cur])
	}
	g.mu.Unlock()
	g.confirm(nil, 0)
	g.mu.Lock()
	defer g.mu.Unlock()
	if d, code, _ := g.hist[0].down(); d {
		t.Errorf("down (%s) after a reply", code)
	}
}

// Every check against the group's URL fails while a real connection gets a
// reply: the group still tests with Linker's URL from then on.
func TestSmartFallsBackWhileInUse(t *testing.T) {
	g := newTestSmart(t, newDestMember("A", fast), newDestMember("B", fast))
	g.link, g.other = "own", "linker"
	g.urlTest = func(_ context.Context, link string, _ adapter.Outbound) (uint16, error) {
		g.confirm(nil, 0) // a reply through A, any time
		if link == "own" {
			return 0, io.EOF
		}
		return 20, nil
	}
	g.hist[0].add(smartResult{at: g.now(), ok: true, ms: 1, dialed: true})
	for range 50 {
		stop := make(chan struct{})
		done := make(chan struct{})
		go func() {
			defer close(done)
			for {
				select {
				case <-stop:
					return
				default:
					g.confirm(nil, 0)
				}
			}
		}()
		g.check(context.Background(), true)
		close(stop)
		<-done
		if g.link != "linker" || g.other != "own" {
			t.Fatalf("testing with %q", g.link)
		}
		g.link, g.other = "own", "linker"
	}
}
