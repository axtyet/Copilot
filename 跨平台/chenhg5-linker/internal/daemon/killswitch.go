package daemon

import (
	"context"
	"errors"
	"runtime"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core"
)

// killSwitch is where the kill switch stands, as the daemon last set it.
type killSwitch struct {
	armed bool
	known bool   // set at least once by this daemon
	err   string // why arming failed; "" when it did not
	old   bool   // it failed because the Linker Helper predates it
}

// killSwitchWanted: the person has enhanced mode and the kill switch on,
// and wants Linker on (st.Running stays set when a start fails, so a core
// that cannot start keeps the block, after a restart of the computer too).
func (s *Service) killSwitchWanted() bool {
	return s.killSwitchAvailable() && s.prof.TUN && s.prof.TUNKillSwitch && s.st.Running
}

// killSwitchAvailable: a desktop where the Helper runs enhanced mode
// (macOS, Linux). Windows runs it in the app itself; not there yet.
func (s *Service) killSwitchAvailable() bool {
	return !s.mobile() && !s.server && runtime.GOOS != "windows"
}

// syncKillSwitchLocked arms or lifts the kill switch to match what the
// person wants. Called after each deliberate change: settings, enhanced
// mode on or off, Linker started, stopped or quit. A crash calls nothing,
// so the block stays. Callers hold s.mu.
func (s *Service) syncKillSwitchLocked() {
	want := s.killSwitchWanted()
	k, ok := s.core.(core.KillSwitch)
	if !ok {
		s.ks = killSwitch{err: errText(want, core.ErrKillSwitchUnsupported)}
		return
	}
	if !want && s.ks.known && !s.ks.armed {
		return // nothing to lift
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	st, err := k.SetKillSwitch(ctx, want)
	if err != nil {
		if !want {
			if errors.Is(err, core.ErrKillSwitchHelperTooOld) || errors.Is(err, core.ErrKillSwitchUnsupported) {
				s.ks = killSwitch{known: true} // nothing there to lift
			} else if s.ks.armed {
				s.event("tun", "the kill switch could not be lifted: %v", err)
			}
			return
		}
		s.ks.err = err.Error()
		s.ks.old = errors.Is(err, core.ErrKillSwitchHelperTooOld)
		s.event("tun", "the kill switch could not be turned on: %v", err)
		return
	}
	s.ks = killSwitch{armed: st.Armed, known: true}
}

func errText(want bool, err error) string {
	if !want {
		return ""
	}
	return err.Error()
}

// killSwitchStatus is the kill switch for GET /v1/settings: armed, and
// blocking when armed while the core does not run.
// A setting that is on but protects nothing says why (inactive).
func (s *Service) killSwitchStatus() *api.KillSwitchStatus {
	if !s.prof.TUNKillSwitch && !s.ks.armed && s.ks.err == "" {
		return nil
	}
	st := &api.KillSwitchStatus{Armed: s.ks.armed, Blocking: s.ks.armed && !s.core.Running(), Error: s.ks.err}
	if s.prof.TUNKillSwitch && !s.ks.armed {
		switch {
		case s.ks.old:
			st.Inactive = api.KillSwitchInactiveHelperOld
		case s.ks.err != "":
			st.Inactive = api.KillSwitchInactiveFailed
		case !s.prof.TUN:
			st.Inactive = api.KillSwitchInactiveTUNOff
		default:
			st.Inactive = api.KillSwitchInactiveOff
		}
	}
	return st
}

// killSwitchWarning says, for a change's warnings, that a kill switch
// turned on protects nothing yet, and why; "" when it protects or is off.
func (s *Service) killSwitchWarning() string {
	st := s.killSwitchStatus()
	if st == nil || st.Inactive == "" {
		return ""
	}
	why := map[string]string{
		api.KillSwitchInactiveTUNOff:    "enhanced mode is off",
		api.KillSwitchInactiveOff:       "Linker is off",
		api.KillSwitchInactiveFailed:    st.Error,
		api.KillSwitchInactiveHelperOld: st.Error + "; update it in the app or with `linker helper update`",
	}[st.Inactive]
	return "kill switch: not active, nothing is blocked: " + why
}
