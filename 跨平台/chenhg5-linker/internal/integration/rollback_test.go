package integration

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/daemon"
	"github.com/chenhg5/linker/internal/update"
)

// TestRollbackThroughCLI: `linker update rollback` against a daemon that
// kept the Linker an update replaced, end to end. Nothing is installed for
// real: the app's installer is a fake that records the file.
func TestRollbackThroughCLI(t *testing.T) {
	var installed []string
	harnessConfig = func(c *daemon.Config) {
		// What an update to this version left: the copy and its note.
		updates := filepath.Join(c.Home, "updates")
		dir := update.PreviousDir(updates)
		os.MkdirAll(dir, 0o700)
		os.WriteFile(filepath.Join(dir, "Linker.exe"), []byte("Linker v0.0.1"), 0o700)
		sum, _ := update.FileSum(filepath.Join(dir, "Linker.exe"))
		note, _ := json.Marshal(map[string]any{"version": "v0.0.1", "to": "v0.0.2", "at": time.Now(), "file": "Linker.exe", "sha256": sum})
		os.WriteFile(filepath.Join(updates, "previous.json"), note, 0o600)
		c.InstallUpdate = func(path string) error { installed = append(installed, path); return nil }
	}
	defer func() { harnessConfig = nil }()
	h := newHarness(t)

	var u api.UpdateInfo
	h.ok(&u, "update", "check")
	if u.Previous == nil || u.Previous.Version != "v0.0.1" || !u.Previous.CanRollback {
		t.Fatalf("update check: previous %+v", u.Previous)
	}
	code, out, errs := h.run("update", "rollback", "--dry-run")
	var r api.UpdateRollbackResult
	if code != 10 || json.Unmarshal([]byte(out), &r) != nil || !r.DryRun || r.Version != "v0.0.1" || r.Profile != api.RollbackProfileUnchanged {
		t.Fatalf("dry run: exit %d %s %s", code, out, errs)
	}
	if code, _, _ := h.run("update", "rollback", "--keep-profile", "--restore-profile"); code != 2 {
		t.Fatalf("both profile choices: exit %d, want 2", code)
	}
	if len(installed) != 0 {
		t.Fatal("installed before going back")
	}
	r = api.UpdateRollbackResult{}
	h.ok(&r, "update", "rollback")
	if r.DryRun || r.Version != "v0.0.1" || len(installed) != 1 || filepath.Base(installed[0]) != "rollback-Linker.exe" {
		t.Fatalf("rollback %+v, installed %v", r, installed)
	}
	// Gone from the previous folder: a second go has nothing to go back to.
	if code, _, _ := h.run("update", "rollback", "--dry-run"); code != 3 {
		t.Fatalf("again: exit %d, want 3 (not found)", code)
	}
}
