package daemon

import (
	"context"
	"errors"
	"sync/atomic"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/core/dual"
)

// atomicCore is fakeCore with a flag background goroutines may read.
type atomicCore struct {
	nopCore
	on *atomic.Bool
}

func (c atomicCore) Check([]byte) error               { return nil }
func (c atomicCore) Start([]byte) error               { c.on.Store(true); return nil }
func (c atomicCore) Stop() error                      { c.on.Store(false); return nil }
func (c atomicCore) Running() bool                    { return c.on.Load() }
func (atomicCore) Groups() ([]core.GroupState, error) { return nil, nil }

// helperFake is the Linker Helper's core: it outlives the app.
type helperFake struct {
	atomicCore
	stops   *atomic.Int32
	pingErr error
}

func (h helperFake) Stop() error                { h.stops.Add(1); return h.atomicCore.Stop() }
func (h helperFake) Ping(context.Context) error { return h.pingErr }

// An update hands the core to the helper, quits without stopping it or the
// system proxy, and the relaunched Linker takes it over.
func TestUpdateHandsTheCoreToTheHelper(t *testing.T) {
	home := t.TempDir()
	var localOn, helperOn atomic.Bool
	var proxyOn bool
	var stops atomic.Int32
	helper := helperFake{atomicCore: atomicCore{on: &helperOn}, stops: &stops}
	open := func(local *atomic.Bool) *Service {
		s, err := New(Config{Home: home, Core: dual.New(atomicCore{on: local}, helper), SystemProxy: countProxy{on: &proxyOn}})
		if err != nil {
			t.Fatal(err)
		}
		return s
	}
	s := open(&localOn)
	if _, err := s.Start(api.StartRequest{SystemProxy: true}); err != nil || !localOn.Load() {
		t.Fatalf("start: %v", err)
	}
	s.handOffToHelper()
	if localOn.Load() || !helperOn.Load() || !s.st.HelperCore {
		t.Fatalf("handoff: local %v helper %v flag %v", localOn.Load(), helperOn.Load(), s.st.HelperCore)
	}
	s.Shutdown() // the app quits for the update
	if !helperOn.Load() || !proxyOn {
		t.Fatalf("after quit: helper %v proxy %v, want both on", helperOn.Load(), proxyOn)
	}
	stopsBefore := stops.Load()
	var local2 atomic.Bool // the new app's own core
	s2 := open(&local2)
	if err := s2.Resume(); err != nil {
		t.Fatal(err)
	}
	if local2.Load() || !helperOn.Load() || !proxyOn || stops.Load() != stopsBefore {
		t.Fatalf("takeover: local %v helper %v proxy %v helper stops %d->%d", local2.Load(), helperOn.Load(), proxyOn, stopsBefore, stops.Load())
	}
	if s2.st.HelperCore {
		t.Fatal("flag kept after the takeover")
	}
	// An ordinary quit later stops it as usual.
	s2.Shutdown()
	if helperOn.Load() || proxyOn {
		t.Fatalf("ordinary quit: helper %v proxy %v", helperOn.Load(), proxyOn)
	}
}

// Without a helper the update quits as before.
func TestUpdateWithoutHelperStopsAsBefore(t *testing.T) {
	home := t.TempDir()
	var localOn, helperOn atomic.Bool
	var proxyOn bool
	var stops atomic.Int32
	helper := helperFake{atomicCore: atomicCore{on: &helperOn}, stops: &stops, pingErr: errors.New("not installed")}
	s, err := New(Config{Home: home, Core: dual.New(atomicCore{on: &localOn}, helper), SystemProxy: countProxy{on: &proxyOn}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.Start(api.StartRequest{SystemProxy: true}); err != nil {
		t.Fatal(err)
	}
	s.handOffToHelper()
	if s.st.HelperCore || helperOn.Load() || !localOn.Load() {
		t.Fatal("handed off without a helper")
	}
	s.Shutdown()
	if localOn.Load() || proxyOn {
		t.Fatal("quit should stop the core and restore the OS proxy")
	}
}

// Restart (the app's button) works as an update does: with the helper the
// proxy keeps running; without it the next Linker turns the core and the
// system proxy back on, and nothing points at a dead port in between.
func TestRestartKeepsTheProxyOrRestoresIt(t *testing.T) {
	for _, withHelper := range []bool{true, false} {
		home := t.TempDir()
		var localOn, helperOn atomic.Bool
		var proxyOn bool
		var stops atomic.Int32
		helper := helperFake{atomicCore: atomicCore{on: &helperOn}, stops: &stops}
		if !withHelper {
			helper.pingErr = errors.New("not installed")
		}
		open := func(local *atomic.Bool) *Service {
			s, err := New(Config{Home: home, Core: dual.New(atomicCore{on: local}, helper), SystemProxy: countProxy{on: &proxyOn}})
			if err != nil {
				t.Fatal(err)
			}
			return s
		}
		s := open(&localOn)
		if _, err := s.Start(api.StartRequest{SystemProxy: true}); err != nil {
			t.Fatal(err)
		}
		s.PrepareRestart()
		s.Shutdown()
		if withHelper && (!helperOn.Load() || !proxyOn) {
			t.Fatalf("helper: after quit helper %v proxy %v, want both on", helperOn.Load(), proxyOn)
		}
		if !withHelper && (localOn.Load() || proxyOn) {
			t.Fatalf("no helper: after quit core %v proxy %v, want both off", localOn.Load(), proxyOn)
		}
		var local2 atomic.Bool
		s2 := open(&local2)
		if err := s2.Resume(); err != nil {
			t.Fatal(err)
		}
		if !proxyOn || (withHelper && !helperOn.Load()) || (!withHelper && !local2.Load()) {
			t.Fatalf("helper %v: after restart proxy %v helper %v local %v", withHelper, proxyOn, helperOn.Load(), local2.Load())
		}
		s2.Shutdown()
	}
}

// A restart that could not start the new Linker leaves nothing to take over.
func TestCancelRestart(t *testing.T) {
	home := t.TempDir()
	var localOn, helperOn atomic.Bool
	var proxyOn bool
	var stops atomic.Int32
	helper := helperFake{atomicCore: atomicCore{on: &helperOn}, stops: &stops}
	s, err := New(Config{Home: home, Core: dual.New(atomicCore{on: &localOn}, helper), SystemProxy: countProxy{on: &proxyOn}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.Start(api.StartRequest{SystemProxy: true}); err != nil {
		t.Fatal(err)
	}
	s.PrepareRestart()
	s.CancelRestart()
	if s.st.HelperCore {
		t.Fatal("handoff flag kept after a cancelled restart")
	}
	s.Shutdown()
	if helperOn.Load() || proxyOn {
		t.Fatalf("an ordinary quit after a cancelled restart left helper %v proxy %v", helperOn.Load(), proxyOn)
	}
}
