package helper

import (
	"context"
	"errors"
	"net/netip"
	"os"
	"path/filepath"
	"runtime"
	"sync"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/core/remote"
	"github.com/chenhg5/linker/internal/killswitch"
)

type recordFW struct {
	mu     sync.Mutex
	plans  []killswitch.Plan
	clears int
}

func (f *recordFW) Apply(p killswitch.Plan) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.plans = append(f.plans, p)
	return nil
}
func (f *recordFW) Clear() error { f.mu.Lock(); defer f.mu.Unlock(); f.clears++; return nil }
func (f *recordFW) last() (killswitch.Plan, int, int) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if len(f.plans) == 0 {
		return killswitch.Plan{}, 0, f.clears
	}
	return f.plans[len(f.plans)-1], len(f.plans), f.clears
}

func serveKillSwitch(t *testing.T, dir string, fw killswitch.Firewall) (*remote.Client, *fakeCore) {
	t.Helper()
	sock := shortSocket(t)
	fc := &fakeCore{}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() {
		done <- Serve(ctx, Options{Socket: sock, Dir: dir, OwnerUID: os.Getuid(), OwnerHome: t.TempDir(), Core: fc, flush: func() {}, killSwitch: fw})
	}()
	t.Cleanup(func() { cancel(); <-done })
	for i := 0; i < 100; i++ {
		if _, err := os.Stat(sock); err == nil {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	return remote.Dial(sock), fc
}

func TestKillSwitchOverTheSocket(t *testing.T) {
	if runtime.GOOS != "linux" && runtime.GOOS != "darwin" {
		t.Skip("Unix sockets with peer credentials")
	}
	ctx := context.Background()
	dir := filepath.Join(t.TempDir(), "d")
	fw := &recordFW{}
	c, _ := serveKillSwitch(t, dir, fw)
	if st, err := c.KillSwitch(ctx); err != nil || st.Armed {
		t.Fatalf("fresh: %+v %v", st, err)
	}
	st, err := c.SetKillSwitch(ctx, true)
	if err != nil || !st.Armed || !st.Blocking {
		t.Fatalf("armed with no core: %+v %v", st, err)
	}
	if p, n, _ := fw.last(); n != 1 || p.TUN != "" {
		t.Fatalf("plan %+v (%d)", p, n)
	}
	// The core starts with a TUN on 127.0.0.1: the block lets that
	// interface through and is no longer blocking.
	if err := c.Start([]byte(`{"inbounds": [{"type": "tun", "tag": "tun-in", "address": ["127.0.0.1/32"]}]}`)); err != nil {
		t.Fatal(err)
	}
	lo := killswitch.InterfaceWith(netipLoopback())
	if p, _, _ := fw.last(); lo == "" || p.TUN != lo {
		t.Fatalf("running: TUN %q, want %q", p.TUN, lo)
	}
	if st, _ := c.KillSwitch(ctx); !st.Armed || st.Blocking {
		t.Fatalf("running: %+v", st)
	}
	if err := c.Stop(); err != nil {
		t.Fatal(err)
	}
	if p, _, clears := fw.last(); p.TUN != "" || clears != 0 {
		t.Fatalf("stopped: the block holds without the TUN: %+v clears %d", p, clears)
	}
	if st, _ := c.KillSwitch(ctx); !st.Armed || !st.Blocking {
		t.Fatalf("stopped: %+v", st)
	}
}

func TestKillSwitchHoldsAgainAfterARestart(t *testing.T) {
	if runtime.GOOS != "linux" && runtime.GOOS != "darwin" {
		t.Skip("Unix sockets with peer credentials")
	}
	ctx := context.Background()
	dir := filepath.Join(t.TempDir(), "d")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	// A Helper armed it, then died.
	if err := killswitch.New(dir, &recordFW{}, killswitch.Self{}).Set(true); err != nil {
		t.Fatal(err)
	}
	fw := &recordFW{}
	c, _ := serveKillSwitch(t, dir, fw)
	if p, n, _ := fw.last(); n != 1 || p.TUN != "" {
		t.Fatalf("the new Helper must hold the block at once: %+v (%d)", p, n)
	}
	if st, err := c.SetKillSwitch(ctx, false); err != nil || st.Armed {
		t.Fatalf("lift: %+v %v", st, err)
	}
	if _, _, clears := fw.last(); clears != 1 {
		t.Fatalf("clears %d", clears)
	}
}

func TestKillSwitchUnsupported(t *testing.T) {
	if runtime.GOOS != "linux" && runtime.GOOS != "darwin" {
		t.Skip("Unix sockets with peer credentials")
	}
	c, _ := serveKillSwitch(t, filepath.Join(t.TempDir(), "d"), failFW{})
	if _, err := c.SetKillSwitch(context.Background(), true); !errors.Is(err, core.ErrKillSwitchUnsupported) {
		t.Fatalf("got %v", err)
	}
}

type failFW struct{}

func (failFW) Apply(killswitch.Plan) error { return killswitch.ErrUnsupported }
func (failFW) Clear() error                { return nil }

func TestTUNAddr(t *testing.T) {
	a := tunAddr([]byte(`{"inbounds": [{"type": "mixed"}, {"type": "tun", "address": ["172.19.0.1/30", "fdfe:dcba:9876::1/126"]}]}`))
	if a.String() != "172.19.0.1" {
		t.Fatalf("got %v", a)
	}
	if tunAddr([]byte(`{"inbounds": [{"type": "mixed"}]}`)).IsValid() {
		t.Fatal("no TUN: no address")
	}
}

func netipLoopback() netip.Addr { return netip.MustParseAddr("127.0.0.1") }

// failingCore fails every start after the first ok ones.
type failingCore struct {
	*fakeCore
	fail bool
}

func (c *failingCore) Start(b []byte) error {
	if c.fail {
		c.fakeCore.started = nil
		return errors.New("start failed")
	}
	return c.fakeCore.Start(b)
}

func TestKillSwitchFailedStartBlocksAgain(t *testing.T) {
	if runtime.GOOS != "linux" && runtime.GOOS != "darwin" {
		t.Skip("Unix sockets with peer credentials")
	}
	ctx := context.Background()
	sock := shortSocket(t)
	fw := &recordFW{}
	fc := &failingCore{fakeCore: &fakeCore{}, fail: true}
	sctx, cancel := context.WithCancel(ctx)
	done := make(chan error, 1)
	go func() {
		done <- Serve(sctx, Options{Socket: sock, Dir: filepath.Join(t.TempDir(), "d"), OwnerUID: os.Getuid(), OwnerHome: t.TempDir(), Core: fc, flush: func() {}, killSwitch: fw})
	}()
	t.Cleanup(func() { cancel(); <-done })
	for i := 0; i < 100; i++ {
		if _, err := os.Stat(sock); err == nil {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	c := remote.Dial(sock)
	if _, err := c.SetKillSwitch(ctx, true); err != nil {
		t.Fatal(err)
	}
	if err := c.Start([]byte(`{"inbounds": [{"type": "tun", "tag": "tun-in", "address": ["127.0.0.1/32"]}]}`)); err == nil {
		t.Fatal("the start should fail")
	}
	fw.mu.Lock()
	plans := append([]killswitch.Plan(nil), fw.plans...)
	fw.mu.Unlock()
	opened := false
	for _, p := range plans {
		opened = opened || p.CoreUp
	}
	if !opened {
		t.Fatalf("the start was not let through: %+v", plans)
	}
	if p, _, _ := fw.last(); p.CoreUp || p.TUN != "" {
		t.Fatalf("after a failed start Linker's own traffic must be blocked again: %+v", p)
	}
	if st, _ := c.KillSwitch(ctx); !st.Armed || !st.Blocking {
		t.Fatalf("status: %+v", st)
	}
}

// shortSocket is a socket path short enough for macOS (104 bytes), which
// t.TempDir under /var/folders with a long test name is not.
func shortSocket(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("", "lk-ks-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	return filepath.Join(dir, "s")
}
