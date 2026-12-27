package daemon

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/helperrev"
)

// ksHelper is the kill switch side of a fake Linker Helper.
type ksHelper struct {
	armed  bool
	calls  int
	starts int
	err    error // what SetKillSwitch answers, when set
}

// ksCore is a core in a Linker Helper that has a kill switch.
type ksCore struct {
	fakeCore
	h *ksHelper
}

func (ksCore) UseRemote(bool) error             { return nil }
func (ksCore) Remoted() bool                    { return true }
func (ksCore) HelperReady(context.Context) bool { return true }
func (ksCore) HelperRevision() string           { return helperrev.Revision }
func (c ksCore) Start(b []byte) error           { c.h.starts++; return c.fakeCore.Start(b) }
func (c ksCore) KillSwitch(context.Context) (core.KillSwitchState, error) {
	return core.KillSwitchState{Armed: c.h.armed, Blocking: c.h.armed && !*c.on}, nil
}
func (c ksCore) SetKillSwitch(_ context.Context, on bool) (core.KillSwitchState, error) {
	c.h.calls++
	if c.h.err != nil {
		return core.KillSwitchState{}, c.h.err
	}
	c.h.armed = on
	return c.KillSwitch(context.Background())
}

func newKillSwitchService(t *testing.T, home string, h *ksHelper, on *bool, extra string) *Service {
	t.Helper()
	if _, err := os.Stat(filepath.Join(home, "profile.yaml")); err != nil {
		if err := os.WriteFile(filepath.Join(home, "profile.yaml"), []byte(groupProfile+"tun: true\n"+extra), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	var proxy bool
	s, err := New(Config{Home: home, Core: ksCore{fakeCore: fakeCore{on: on}, h: h}, SystemProxy: countProxy{on: &proxy}})
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func ksStatus(s *Service) api.KillSwitchStatus {
	if st := s.Settings().KillSwitch; st != nil {
		return *st
	}
	return api.KillSwitchStatus{}
}

func TestKillSwitchFollowsWhatThePersonWants(t *testing.T) {
	skipKillSwitchHere(t)
	h := &ksHelper{}
	var on bool
	s := newKillSwitchService(t, t.TempDir(), h, &on, "")
	if _, err := s.Start(api.StartRequest{}); err != nil {
		t.Fatal(err)
	}
	if h.armed || s.Settings().KillSwitch != nil || *s.Settings().TUNKillSwitch {
		t.Fatalf("off by default: armed %v, %+v", h.armed, s.Settings().KillSwitch)
	}

	// Turned on: armed at once, without reloading the core.
	starts := h.starts
	ch, err := s.PatchSettings(api.SettingsPatch{TUNKillSwitch: ptrTo(true)})
	if err != nil || !ch.Applied || len(ch.Warnings) != 0 {
		t.Fatalf("turn on: %+v %v", ch, err)
	}
	if !h.armed || h.starts != starts {
		t.Fatalf("armed %v, core restarted %d times", h.armed, h.starts-starts)
	}
	if st := ksStatus(s); !st.Armed || st.Blocking {
		t.Fatalf("running: %+v", st)
	}
	if !*s.Settings().TUNKillSwitch {
		t.Fatal("the setting reads back on")
	}

	// The core dies (no deliberate stop): the block stays and blocks.
	on = false
	if st := ksStatus(s); !st.Armed || !st.Blocking || !h.armed {
		t.Fatalf("core gone: %+v (helper armed %v)", st, h.armed)
	}

	// Stopping Linker on purpose lifts it; starting again arms it.
	on = true
	if _, err := s.Stop(); err != nil {
		t.Fatal(err)
	}
	if h.armed {
		t.Fatal("Stop must lift the block")
	}
	if _, err := s.Start(api.StartRequest{}); err != nil || !h.armed {
		t.Fatalf("start again: armed %v, %v", h.armed, err)
	}

	// Turning enhanced mode off lifts it; on again arms it.
	if _, err := s.SetTUN(api.TUNRequest{Enabled: false}); err != nil || h.armed {
		t.Fatalf("enhanced mode off: armed %v, %v", h.armed, err)
	}
	if _, err := s.SetTUN(api.TUNRequest{Enabled: true}); err != nil || !h.armed {
		t.Fatalf("enhanced mode on: armed %v, %v", h.armed, err)
	}

	// Turning the setting off lifts it.
	if _, err := s.PatchSettings(api.SettingsPatch{TUNKillSwitch: ptrTo(false)}); err != nil || h.armed {
		t.Fatalf("setting off: armed %v, %v", h.armed, err)
	}
	if s.Settings().KillSwitch != nil {
		t.Fatalf("off and lifted: %+v", s.Settings().KillSwitch)
	}
}

func TestKillSwitchQuitLiftsUpdateKeeps(t *testing.T) {
	skipKillSwitchHere(t)
	home := t.TempDir()
	h := &ksHelper{}
	var on bool
	s := newKillSwitchService(t, home, h, &on, "tun_kill_switch: true\n")
	if _, err := s.Start(api.StartRequest{}); err != nil || !h.armed {
		t.Fatalf("start: armed %v %v", h.armed, err)
	}
	// Quitting from the menu lifts it, and the next launch arms it again.
	s.Shutdown()
	if h.armed {
		t.Fatal("quit must lift the block")
	}
	s = newKillSwitchService(t, home, h, &on, "")
	if err := s.Resume(); err != nil || !h.armed {
		t.Fatalf("relaunch: armed %v %v", h.armed, err)
	}
	// Quitting for an update leaves the core and the block in the Helper.
	s.mu.Lock()
	s.st.HelperCore = true
	s.mu.Unlock()
	s.Shutdown()
	if !h.armed {
		t.Fatal("an update handoff must keep the block")
	}
}

func TestKillSwitchHoldsWhenTheCoreCannotStart(t *testing.T) {
	skipKillSwitchHere(t)
	home := t.TempDir()
	h := &ksHelper{armed: true} // armed before the computer restarted
	var on bool
	s := newKillSwitchService(t, home, h, &on, "tun_kill_switch: true\n")
	s.mu.Lock()
	s.st.Running = true // Linker was on
	s.mu.Unlock()
	if !s.killSwitchWanted() {
		t.Fatal("wanted")
	}
	s.mu.Lock()
	s.syncKillSwitchLocked()
	s.mu.Unlock()
	if !h.armed {
		t.Fatal("the block must hold until Linker is turned off")
	}
}

func TestKillSwitchOldHelper(t *testing.T) {
	skipKillSwitchHere(t)
	h := &ksHelper{err: core.ErrKillSwitchHelperTooOld}
	var on bool
	s := newKillSwitchService(t, t.TempDir(), h, &on, "")
	if _, err := s.Start(api.StartRequest{}); err != nil {
		t.Fatalf("an old Helper must not stop Linker starting: %v", err)
	}
	if s.Settings().KillSwitch != nil {
		t.Fatalf("off: nothing to say: %+v", s.Settings().KillSwitch)
	}
	ch, err := s.PatchSettings(api.SettingsPatch{TUNKillSwitch: ptrTo(true)})
	if err != nil || len(ch.Warnings) != 1 {
		t.Fatalf("turn on with an old Helper: %+v %v", ch, err)
	}
	if st := ksStatus(s); st.Armed || st.Error == "" {
		t.Fatalf("status: %+v", st)
	}
}

func skipKillSwitchHere(t *testing.T) {
	t.Helper()
	if runtime.GOOS == "windows" {
		t.Skip("the kill switch is for macOS and Linux")
	}
}

func TestKillSwitchNotOfferedOnWindows(t *testing.T) {
	if runtime.GOOS != "windows" {
		t.Skip("Windows")
	}
	var on bool
	s := newKillSwitchService(t, t.TempDir(), &ksHelper{}, &on, "")
	if s.Settings().TUNKillSwitch != nil {
		t.Fatal("not offered on Windows")
	}
	if _, err := s.PatchSettings(api.SettingsPatch{TUNKillSwitch: ptrTo(true)}); err == nil {
		t.Fatal("turning it on must be refused")
	}
}

// A kill switch turned on that protects nothing says so, and why.
func TestKillSwitchSaysWhenNotActive(t *testing.T) {
	skipKillSwitchHere(t)
	h := &ksHelper{}
	var on bool
	s := newKillSwitchService(t, t.TempDir(), h, &on, "")
	// Linker off.
	ch, err := s.PatchSettings(api.SettingsPatch{TUNKillSwitch: ptrTo(true)})
	if err != nil || len(ch.Warnings) != 1 || !strings.Contains(ch.Warnings[0], "not active") || !strings.Contains(ch.Warnings[0], "Linker is off") {
		t.Fatalf("Linker off: %+v %v", ch, err)
	}
	if st := ksStatus(s); st.Armed || st.Inactive != api.KillSwitchInactiveOff {
		t.Fatalf("Linker off: %+v", st)
	}
	// On: active, nothing to say.
	if _, err := s.Start(api.StartRequest{}); err != nil {
		t.Fatal(err)
	}
	if st := ksStatus(s); !st.Armed || st.Inactive != "" {
		t.Fatalf("on: %+v", st)
	}
	// Enhanced mode off.
	if _, err := s.SetTUN(api.TUNRequest{Enabled: false}); err != nil {
		t.Fatal(err)
	}
	if st := ksStatus(s); st.Armed || st.Inactive != api.KillSwitchInactiveTUNOff {
		t.Fatalf("enhanced mode off: %+v", st)
	}
	// An old Helper: says so, and how to update it.
	if _, err := s.SetTUN(api.TUNRequest{Enabled: true}); err != nil {
		t.Fatal(err)
	}
	h.err = core.ErrKillSwitchHelperTooOld
	if _, err := s.PatchSettings(api.SettingsPatch{TUNKillSwitch: ptrTo(false)}); err != nil {
		t.Fatal(err)
	}
	ch, err = s.PatchSettings(api.SettingsPatch{TUNKillSwitch: ptrTo(true)})
	if err != nil || len(ch.Warnings) != 1 || !strings.Contains(ch.Warnings[0], "older than Linker") || !strings.Contains(ch.Warnings[0], "linker helper update") {
		t.Fatalf("old Helper: %+v %v", ch, err)
	}
	if st := ksStatus(s); st.Armed || st.Inactive != api.KillSwitchInactiveHelperOld {
		t.Fatalf("old Helper: %+v", st)
	}
	// Updating the Helper arms it.
	h.err = nil
	s.installHelper = func() error { return nil }
	if err := s.InstallHelper(); err != nil {
		t.Fatal(err)
	}
	if st := ksStatus(s); !st.Armed || st.Inactive != "" {
		t.Fatalf("after the update: %+v", st)
	}
	// Another failure is reported as such.
	if _, err := s.PatchSettings(api.SettingsPatch{TUNKillSwitch: ptrTo(false)}); err != nil {
		t.Fatal(err)
	}
	h.err = errors.New("nft: not found")
	if _, err := s.PatchSettings(api.SettingsPatch{TUNKillSwitch: ptrTo(true)}); err != nil {
		t.Fatal(err)
	}
	if st := ksStatus(s); st.Armed || st.Inactive != api.KillSwitchInactiveFailed || st.Error == "" {
		t.Fatalf("failed: %+v", st)
	}
}
