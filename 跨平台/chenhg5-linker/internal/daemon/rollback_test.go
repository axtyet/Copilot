package daemon

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/update"
	"github.com/chenhg5/linker/internal/version"
)

// rollbackService has a kept copy of v0.0.1 named file, as an update to
// this version leaves it, with the backup saved just before the update;
// installed records what the app was asked to install.
func rollbackService(t *testing.T, file string) (s *Service, installed *[]string) {
	t.Helper()
	s, _ = newBackupService(t)
	installed = new([]string)
	s.installUpdate = func(path string) error {
		if _, err := os.Stat(path); err != nil {
			t.Errorf("install %s: %v", path, err)
		}
		*installed = append(*installed, path)
		return nil
	}
	s.mu.Lock()
	b, err := s.saveBackupLocked("before updating to " + version.Version)
	s.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	keptCopy(t, s, file)
	sum, _ := update.FileSum(filepath.Join(update.PreviousDir(s.updatesDir()), file))
	writePrevious(s.previousPath(), previousInfo{Version: "v0.0.1", To: version.Version, Backup: b.ID, At: s.now(), File: file, SHA256: sum})
	return s, installed
}

func rollbackCode(err error) string {
	var e *api.Error
	if errors.As(err, &e) {
		return e.Code
	}
	return ""
}

func TestRollbackUpdate(t *testing.T) {
	ctx := context.Background()

	t.Run("nothing kept", func(t *testing.T) {
		s, _ := newBackupService(t)
		s.installUpdate = func(string) error { return nil }
		if _, err := s.RollbackUpdate(ctx, api.UpdateRollback{DryRun: true}); rollbackCode(err) != api.CodeNotFound {
			t.Fatalf("got %v, want not_found", err)
		}
		if s.UpdateInfo(ctx, false).Previous != nil {
			t.Error("UpdateInfo shows a previous version")
		}
	})

	t.Run("the profile is unchanged", func(t *testing.T) {
		s, installed := rollbackService(t, "Linker.exe")
		prev := s.UpdateInfo(ctx, false).Previous
		if prev == nil || prev.Version != "v0.0.1" || !prev.CanRollback || !prev.Until.Equal(prev.At.Add(keepPrevious)) {
			t.Fatalf("UpdateInfo.Previous = %+v", prev)
		}
		r, err := s.RollbackUpdate(ctx, api.UpdateRollback{DryRun: true})
		if err != nil || r.Version != "v0.0.1" || r.From != version.Version || r.ProfileChanged || r.Profile != api.RollbackProfileUnchanged {
			t.Fatalf("dry run %+v, %v", r, err)
		}
		if len(*installed) != 0 {
			t.Fatal("a dry run installed")
		}
		if _, err := s.RollbackUpdate(ctx, api.UpdateRollback{}); err != nil {
			t.Fatal(err)
		}
		want := filepath.Join(s.updatesDir(), "rollback-Linker.exe")
		if len(*installed) != 1 || (*installed)[0] != want {
			t.Fatalf("installed %v, want %s", *installed, want)
		}
		// The note now describes this version, which the older one keeps.
		if _, err := os.Stat(s.previousPath()); !os.IsNotExist(err) {
			t.Error("the old note is left")
		}
		p, err := readPrevious(s.pendingPath())
		if err != nil || p.Version != version.Version || p.To != "v0.0.1" || p.Backup == "" {
			t.Errorf("pending note %+v, %v", p, err)
		}
		if s.st.UpdateDismissed != version.Version {
			t.Errorf("dismissed %q: Linker would remind of %s again", s.st.UpdateDismissed, version.Version)
		}
	})

	t.Run("the profile changed: keep it", func(t *testing.T) {
		s, installed := rollbackService(t, "Linker.exe")
		if _, err := s.SetMode(api.ModeRequest{Mode: "direct"}); err != nil {
			t.Fatal(err)
		}
		r, err := s.RollbackUpdate(ctx, api.UpdateRollback{DryRun: true})
		if err != nil || !r.ProfileChanged || len(r.Changes) == 0 || r.Profile != "" {
			t.Fatalf("dry run %+v, %v", r, err)
		}
		if _, err := s.RollbackUpdate(ctx, api.UpdateRollback{}); rollbackCode(err) != api.CodeBadRequest {
			t.Fatalf("no choice: got %v, want bad_request", err)
		}
		if len(*installed) != 0 {
			t.Fatal("installed without a choice")
		}
		r, err = s.RollbackUpdate(ctx, api.UpdateRollback{Profile: api.RollbackProfileKeep})
		if err != nil || r.Profile != api.RollbackProfileKeep || len(*installed) != 1 {
			t.Fatalf("%+v, %v, installed %v", r, err, *installed)
		}
		if s.prof.Mode != "direct" {
			t.Errorf("mode %q: the profile was not kept", s.prof.Mode)
		}
	})

	t.Run("the profile changed: restore it", func(t *testing.T) {
		s, installed := rollbackService(t, "Linker.exe")
		before := s.prof.Mode
		if before == "direct" {
			t.Fatal("the test needs a mode other than direct to start with")
		}
		if _, err := s.SetMode(api.ModeRequest{Mode: "direct"}); err != nil {
			t.Fatal(err)
		}
		r, err := s.RollbackUpdate(ctx, api.UpdateRollback{Profile: api.RollbackProfileRestore})
		if err != nil || r.Profile != api.RollbackProfileRestore || len(*installed) != 1 {
			t.Fatalf("%+v, %v, installed %v", r, err, *installed)
		}
		if s.prof.Mode != before {
			t.Errorf("mode %q, want %q from before the update", s.prof.Mode, before)
		}
	})

	t.Run("a macOS app", func(t *testing.T) {
		s, installed := rollbackService(t, update.MacPreviousName)
		if _, err := s.RollbackUpdate(ctx, api.UpdateRollback{}); err != nil {
			t.Fatal(err)
		}
		if want := filepath.Join(s.updatesDir(), "Linker.app"); len(*installed) != 1 || (*installed)[0] != want {
			t.Fatalf("installed %v, want %s", *installed, want)
		}
	})

	t.Run("the install fails", func(t *testing.T) {
		s, _ := rollbackService(t, "Linker.exe")
		s.installUpdate = func(string) error { return errors.New("no") }
		if _, err := s.RollbackUpdate(ctx, api.UpdateRollback{}); rollbackCode(err) != api.CodeInternal {
			t.Fatalf("got %v, want internal", err)
		}
		if s.UpdateInfo(ctx, false).Previous == nil {
			t.Error("the kept copy is gone after a failed install")
		}
		if _, err := os.Stat(s.pendingPath()); !os.IsNotExist(err) {
			t.Error("a pending note is left")
		}
		if s.st.UpdateDismissed == version.Version {
			t.Error("the release is dismissed although Linker did not go back")
		}
	})

	t.Run("a damaged copy", func(t *testing.T) {
		s, installed := rollbackService(t, "Linker.exe")
		os.WriteFile(filepath.Join(update.PreviousDir(s.updatesDir()), "Linker.exe"), []byte("changed"), 0o700)
		if _, err := s.RollbackUpdate(ctx, api.UpdateRollback{}); rollbackCode(err) != api.CodeNotFound {
			t.Fatalf("got %v, want not_found", err)
		}
		if len(*installed) != 0 || s.UpdateInfo(ctx, false).Previous != nil {
			t.Error("a damaged copy was installed or kept")
		}
		if !hasEventText(s, "damaged") {
			t.Error("no event says why")
		}
	})

	t.Run("forget", func(t *testing.T) {
		s, installed := rollbackService(t, "Linker.exe")
		r, err := s.RollbackUpdate(ctx, api.UpdateRollback{Forget: true, DryRun: true})
		if err != nil || !r.Forgotten || s.UpdateInfo(ctx, false).Previous == nil {
			t.Fatalf("dry run %+v, %v", r, err)
		}
		if r, err = s.RollbackUpdate(ctx, api.UpdateRollback{Forget: true}); err != nil || !r.Forgotten {
			t.Fatalf("%+v, %v", r, err)
		}
		if len(*installed) != 0 || s.UpdateInfo(ctx, false).Previous != nil {
			t.Error("forget installed, or kept the copy")
		}
		if _, err := os.Stat(update.PreviousDir(s.updatesDir())); !os.IsNotExist(err) {
			t.Error("the folder is left")
		}
	})

	t.Run("an expired copy", func(t *testing.T) {
		s, _ := rollbackService(t, "Linker.exe")
		p, _ := readPrevious(s.previousPath())
		p.At = s.now().Add(-keepPrevious - time.Hour)
		writePrevious(s.previousPath(), p)
		s.settlePrevious()
		if _, err := s.RollbackUpdate(ctx, api.UpdateRollback{DryRun: true}); rollbackCode(err) != api.CodeNotFound {
			t.Fatalf("got %v, want not_found", err)
		}
	})

	t.Run("an unknown profile choice", func(t *testing.T) {
		s, _ := rollbackService(t, "Linker.exe")
		if _, err := s.RollbackUpdate(ctx, api.UpdateRollback{Profile: "merge"}); rollbackCode(err) != api.CodeBadRequest {
			t.Fatalf("got %v, want bad_request", err)
		}
	})
}
