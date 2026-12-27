package daemon

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/helperrev"
)

// TestTUNOtherAccount: a start refused because enhanced mode runs for
// another account says so, with what to do, and is not retryable as it is.
func TestTUNOtherAccount(t *testing.T) {
	e := tunOtherAccount(fmt.Errorf("sing-box: %w (the previous config runs again)", core.ErrTUNOtherAccount))
	if e == nil || e.ReasonCode != api.ReasonTUNOtherAccount || e.Retryable || e.Suggestion == "" || e.Code != api.CodeUnavailable {
		t.Fatalf("got %+v", e)
	}
	if tunOtherAccount(errors.New("sing-box start: another error")) != nil {
		t.Error("another error was taken for this one")
	}
}

// tunRefusingCore runs any config but one with enhanced mode, as while
// another account on the computer has it on. It answers as a ready
// Linker Helper does.
type tunRefusingCore struct{ fakeCore }

func (tunRefusingCore) UseRemote(bool) error             { return nil }
func (tunRefusingCore) Remoted() bool                    { return true }
func (tunRefusingCore) HelperReady(context.Context) bool { return true }
func (tunRefusingCore) HelperRevision() string           { return helperrev.Revision }

var tunConfig = regexp.MustCompile(`"type":\s*"tun"`)

func (c tunRefusingCore) Start(cfg []byte) error {
	if tunConfig.Match(cfg) {
		return fmt.Errorf("sing-box: %w", core.ErrTUNOtherAccount)
	}
	return c.fakeCore.Start(cfg)
}

// TestSetTUNOtherAccount: turning enhanced mode on while another account
// has it answers tun.other_account, and Linker keeps running in normal
// mode.
func TestSetTUNOtherAccount(t *testing.T) {
	home := t.TempDir()
	if err := os.WriteFile(filepath.Join(home, "profile.yaml"), []byte(groupProfile), 0o600); err != nil {
		t.Fatal(err)
	}
	var on, proxy bool
	s, err := New(Config{Home: home, Core: tunRefusingCore{fakeCore{on: &on}}, SystemProxy: countProxy{on: &proxy}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.Start(api.StartRequest{}); err != nil {
		t.Fatal(err)
	}
	_, err = s.SetTUN(api.TUNRequest{Enabled: true})
	var e *api.Error
	if !errors.As(err, &e) || e.ReasonCode != api.ReasonTUNOtherAccount || e.Retryable {
		t.Fatalf("enhanced mode on: %v", err)
	}
	s.mu.Lock()
	tun := s.prof.TUN
	s.mu.Unlock()
	if tun {
		t.Error("enhanced mode stays on in the profile")
	}
	if !on {
		t.Error("Linker is not running in normal mode")
	}
}
