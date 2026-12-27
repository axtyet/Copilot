package daemon

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/elevation"
	"github.com/chenhg5/linker/internal/version"
)

// fakeShared is a SharedInstall with a kept version.
type fakeShared struct {
	kept, installed string
	at              time.Time
	err             error // what Rollback and ForgetPrevious answer
	rolledBack      int
	forgotten       int
}

func (f *fakeShared) Previous() (string, time.Time, bool) { return f.kept, f.at, f.kept != "" }
func (f *fakeShared) Installed() string                   { return f.installed }
func (f *fakeShared) Rollback() error {
	f.rolledBack++
	return f.err
}
func (f *fakeShared) ForgetPrevious() error {
	if f.err == nil {
		f.forgotten++
		f.kept = ""
	}
	return f.err
}

func withVersion(t *testing.T, v string) {
	old := version.Version
	version.Version = v
	t.Cleanup(func() { version.Version = old })
}

// TestSharedInstallRollback: installed for everyone, the kept version is
// the computer's, going back and removing it ask an administrator, and a
// refused prompt changes nothing and says so.
func TestSharedInstallRollback(t *testing.T) {
	ctx := context.Background()
	withVersion(t, "v0.9.0")
	s, _ := newBackupService(t)
	s.installUpdate = func(string) error { return nil }
	f := &fakeShared{kept: "v0.8.0", installed: "v0.9.0", at: time.Now()}
	s.shared = f

	prev := s.UpdateInfo(ctx, false).Previous
	if prev == nil || prev.Version != "v0.8.0" || !prev.CanRollback || !prev.NeedsAdmin {
		t.Fatalf("previous: %+v", prev)
	}

	// Refused: nothing changes, reason admin.cancelled.
	f.err = elevation.ErrCancelled
	_, err := s.RollbackUpdate(ctx, api.UpdateRollback{})
	var e *api.Error
	if !errors.As(err, &e) || e.ReasonCode != api.ReasonAdminCancelled || f.rolledBack != 1 {
		t.Fatalf("refused prompt: %v (%d)", err, f.rolledBack)
	}
	if s.UpdateInfo(ctx, false).Previous == nil {
		t.Error("the kept version is gone after a refused prompt")
	}

	// Approved.
	f.err = nil
	res, err := s.RollbackUpdate(ctx, api.UpdateRollback{})
	if err != nil || res.Version != "v0.8.0" || f.rolledBack != 2 {
		t.Fatalf("going back: %+v, %v", res, err)
	}
	if _, d := s.updateReminders(); d != "v0.9.0" {
		t.Errorf("the newer release is not dismissed: %q", d)
	}

	// Removing it.
	if _, err := s.RollbackUpdate(ctx, api.UpdateRollback{Forget: true}); err != nil || f.forgotten != 1 {
		t.Fatalf("forget: %v (%d)", err, f.forgotten)
	}
	if s.UpdateInfo(ctx, false).Previous != nil {
		t.Error("still a previous version")
	}
}

// TestSharedInstallUpdatedElsewhere: another account updated the shared
// program, so this Linker offers a restart, not the same update again.
func TestSharedInstallUpdatedElsewhere(t *testing.T) {
	ctx := context.Background()
	withVersion(t, "v0.8.0")
	s, _ := newBackupService(t)
	s.installUpdate = func(string) error { return nil }
	s.shared = &fakeShared{installed: "v0.9.0"}
	info := s.UpdateInfo(ctx, false)
	if info.Installed != "v0.9.0" || info.Newer {
		t.Errorf("updated elsewhere: installed %q, newer %v", info.Installed, info.Newer)
	}
	s.shared = &fakeShared{installed: "v0.8.0"}
	if info := s.UpdateInfo(ctx, false); info.Installed != "" {
		t.Errorf("same version installed: %q", info.Installed)
	}
}
