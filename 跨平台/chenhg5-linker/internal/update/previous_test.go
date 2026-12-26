package update

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

func withFree(t *testing.T, free uint64, err error) {
	old := diskFree
	diskFree = func(string) (uint64, error) { return free, err }
	t.Cleanup(func() { diskFree = old })
}

func TestRoomToKeep(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "updates", PreviousDirName) // not there yet
	withFree(t, 300, nil)
	if !RoomToKeep(dir, 100) || RoomToKeep(dir, 101) {
		t.Error("room is three times the copy")
	}
	withFree(t, 0, errors.New("statfs"))
	if RoomToKeep(dir, 1) {
		t.Error("kept without knowing the free space")
	}
}

func TestPathSize(t *testing.T) {
	dir := t.TempDir()
	os.MkdirAll(filepath.Join(dir, "a.app", "Contents"), 0o700)
	os.WriteFile(filepath.Join(dir, "a.app", "Contents", "x"), make([]byte, 10), 0o600)
	os.WriteFile(filepath.Join(dir, "a.app", "y"), make([]byte, 5), 0o600)
	if n := PathSize(filepath.Join(dir, "a.app")); n != 15 {
		t.Errorf("bundle: %d", n)
	}
	if n := PathSize(filepath.Join(dir, "a.app", "y")); n != 5 {
		t.Errorf("file: %d", n)
	}
}

// TestKeepPrevious: the old copy replaces what was kept before; when it
// cannot be kept, nothing is, since the older copy is no longer the
// version before this one.
func TestKeepPrevious(t *testing.T) {
	dir := t.TempDir()
	prev := PreviousDir(dir)
	os.MkdirAll(prev, 0o700)
	os.WriteFile(filepath.Join(prev, "Linker.exe"), []byte("v1"), 0o600)
	old := filepath.Join(dir, "Linker.exe.old")
	os.WriteFile(old, []byte("v2"), 0o600)
	if err := keepPrevious(old, prev, "Linker.exe"); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(filepath.Join(prev, "Linker.exe")); string(b) != "v2" {
		t.Errorf("kept %q", b)
	}
	if _, err := os.Stat(old); !os.IsNotExist(err) {
		t.Errorf("the old file is still there: %v", err)
	}
	if err := keepPrevious(filepath.Join(dir, "missing"), prev, "Linker.exe"); err == nil {
		t.Fatal("kept a file that is not there")
	}
	if _, err := os.Stat(prev); !os.IsNotExist(err) {
		t.Errorf("an out-of-date copy stayed: %v", err)
	}
}

func TestSwapExeKeepsThePrevious(t *testing.T) {
	dir := t.TempDir()
	src, target := filepath.Join(dir, "new.exe"), filepath.Join(dir, "Linker.exe")
	os.WriteFile(src, []byte("new"), 0o600)
	os.WriteFile(target, []byte("old"), 0o600)
	prev := PreviousDir(filepath.Join(dir, "updates"))
	if err := swapExe(src, target, prev, 3, time.Millisecond); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(target); string(b) != "new" {
		t.Fatalf("target = %q", b)
	}
	if b, _ := os.ReadFile(filepath.Join(prev, "Linker.exe")); string(b) != "old" {
		t.Errorf("previous = %q", b)
	}
	if _, err := os.Stat(target + ".old"); !os.IsNotExist(err) {
		t.Errorf(".old left: %v", err)
	}
}

// TestMacInstallScript runs the script InstallMac writes on fake bundles
// (ditto is macOS's; cp -R does the same here).
func TestMacInstallScript(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("sh")
	}
	done := exec.Command("true")
	if err := done.Run(); err != nil {
		t.Skip(err)
	}
	pid := done.Process.Pid // has exited
	for _, c := range []struct {
		name       string
		keep, fail bool
		bundle     string // what Linker.app holds afterwards
		previous   string // what the kept copy holds; "" none
	}{
		{"kept", true, false, "v2", "v1"},
		{"no room", false, false, "v2", ""},
		{"failed", true, true, "v1", "v0"},
	} {
		t.Run(c.name, func(t *testing.T) {
			dir := t.TempDir()
			bundle, staged := filepath.Join(dir, "Applications", "Linker.app"), filepath.Join(dir, "updates", "Linker.app")
			prev := PreviousDir(filepath.Join(dir, "updates"))
			for path, v := range map[string]string{bundle: "v1", staged: "v2", filepath.Join(prev, MacPreviousName): "v0"} {
				os.MkdirAll(filepath.Join(path, "Contents"), 0o700)
				os.WriteFile(filepath.Join(path, "Contents", "version"), []byte(v), 0o600)
			}
			body := macInstallScript(bundle, staged, prev, c.keep, pid, false)
			copyCmd := "cp -R"
			if c.fail {
				copyCmd = "false"
			}
			body = strings.ReplaceAll(body, "/usr/bin/ditto", copyCmd)
			script := filepath.Join(dir, "install.sh")
			os.WriteFile(script, []byte(body), 0o700)
			if out, err := exec.Command("/bin/sh", script).CombinedOutput(); err != nil {
				t.Fatalf("%v: %s", err, out)
			}
			if b, _ := os.ReadFile(filepath.Join(bundle, "Contents", "version")); string(b) != c.bundle {
				t.Errorf("Linker.app holds %q", b)
			}
			b, err := os.ReadFile(filepath.Join(prev, MacPreviousName, "Contents", "version"))
			if c.previous == "" {
				if _, serr := os.Stat(prev); !os.IsNotExist(serr) {
					t.Errorf("previous left: %q", b)
				}
			} else if err != nil || string(b) != c.previous {
				t.Errorf("previous holds %q (%v)", b, err)
			}
			// macOS must not take the kept copy for an app, and Spotlight
			// skips its folder.
			if entries, _ := os.ReadDir(prev); c.previous != "" && (len(entries) != 1 || strings.HasSuffix(entries[0].Name(), ".app")) {
				t.Errorf("kept as %v: an .app", entries)
			}
			if !strings.HasSuffix(prev, ".noindex") || !strings.HasSuffix(stagingDir(prev), ".noindex") {
				t.Errorf("%s or its staging folder is indexed", prev)
			}
			for _, left := range []string{bundle + ".old", stagingDir(prev)} {
				if _, err := os.Stat(left); !os.IsNotExist(err) {
					t.Errorf("%s left", left)
				}
			}
		})
	}
}
