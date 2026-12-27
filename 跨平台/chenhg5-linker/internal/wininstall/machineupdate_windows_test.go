//go:build windows

package wininstall

import (
	"crypto/sha256"
	"crypto/x509"
	"encoding/hex"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"

	"github.com/chenhg5/linker/internal/update"
)

// releaseSums is a fake fetch of SHA256SUMS listing content as release
// tag's Windows asset.
func releaseSums(t *testing.T, tag, content string) sumsFetcher {
	t.Helper()
	sum := sha256.Sum256([]byte(content))
	return func(version, proxy string) ([]byte, error) {
		if version != tag {
			return nil, fmt.Errorf("asked for %s, not %s", version, tag)
		}
		return []byte(hex.EncodeToString(sum[:]) + "  " + update.AssetName(tag, "windows", runtime.GOARCH) + "\n"), nil
	}
}

// installedForAllUsers is testMachineLayout with Linker 0.8.0 installed.
func installedForAllUsers(t *testing.T) Layout {
	t.Helper()
	l := testMachineLayout(t)
	fakeVersions(&l, "0.8.0")
	src := filepath.Join(t.TempDir(), "Linker.exe")
	writeFile(t, src, "Linker 0.8.0")
	if err := asInstaller(t, func() error { return installAllUsers(l, src) }); err != nil {
		t.Fatalf("installAllUsers: %v", err)
	}
	return l
}

// download writes an update file as the person's Linker downloads it.
func download(t *testing.T, tag, content string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "Linker_"+tag+"_windows_amd64.exe")
	writeFile(t, path, content)
	return path
}

// TestApplyUpdateAndGoBack: the elevated step installs an update only
// when its own copy matches the release's SHA256SUMS and it is newer,
// keeps the version it replaced, and goes back to that one (keeping the
// newer in turn) only while it matches its recorded SHA-256.
func TestApplyUpdateAndGoBack(t *testing.T) {
	l := installedForAllUsers(t)
	m := l.Machine
	run := func(f func() error) error { return asInstaller(t, f) }

	// A file that is not the release's: refused, nothing changes.
	bad := download(t, "v0.9.0", "Linker 0.9.0 but changed")
	err := run(func() error {
		return applyUpdate(l, UpdateArgs{Step: StepApply, File: bad, Version: "v0.9.0"}, releaseSums(t, "v0.9.0", "Linker 0.9.0"))
	})
	if ExitCode(err) != ExitChecksum {
		t.Fatalf("a file not matching SHA256SUMS: %v", err)
	}
	if got := readFile(t, m.InstallExe()); got != "Linker 0.8.0" {
		t.Fatalf("program holds %q", got)
	}
	if _, err := os.Stat(m.StagingDir()); !os.IsNotExist(err) {
		t.Errorf("staging left behind: %v", err)
	}

	// The release's file: installed, 0.8.0 kept.
	good := download(t, "v0.9.0", "Linker 0.9.0")
	if err := run(func() error {
		return applyUpdate(l, UpdateArgs{Step: StepApply, File: good, Version: "v0.9.0"}, releaseSums(t, "v0.9.0", "Linker 0.9.0"))
	}); err != nil {
		t.Fatalf("applyUpdate: %v", err)
	}
	if got := readFile(t, m.InstallExe()); got != "Linker 0.9.0" {
		t.Fatalf("program holds %q", got)
	}
	p, err := m.ReadPrevious()
	if err != nil || p.Version != "0.8.0" || p.To != "v0.9.0" {
		t.Fatalf("previous: %+v, %v", p, err)
	}
	if got := readFile(t, filepath.Join(m.PreviousDir(), ExeName)); got != "Linker 0.8.0" {
		t.Errorf("kept copy holds %q", got)
	}

	// Not newer: refused.
	same := download(t, "v0.9.0", "Linker 0.9.0")
	err = run(func() error {
		return applyUpdate(l, UpdateArgs{Step: StepApply, File: same, Version: "v0.9.0"}, releaseSums(t, "v0.9.0", "Linker 0.9.0"))
	})
	if ExitCode(err) != ExitNotNewer {
		t.Fatalf("the same version again: %v", err)
	}

	// Going back: 0.8.0 returns, 0.9.0 is kept.
	if err := run(func() error { return rollbackMachine(l) }); err != nil {
		t.Fatalf("rollbackMachine: %v", err)
	}
	if got := readFile(t, m.InstallExe()); got != "Linker 0.8.0" {
		t.Fatalf("after going back the program holds %q", got)
	}
	if p, err := m.ReadPrevious(); err != nil || p.Version != "0.9.0" {
		t.Fatalf("previous after going back: %+v, %v", p, err)
	}

	// A kept copy that changed is not installed, and is forgotten.
	writeFile(t, filepath.Join(m.PreviousDir(), ExeName), "Linker 0.9.0 but changed")
	if err := run(func() error { return rollbackMachine(l) }); ExitCode(err) != ExitNoPrevious {
		t.Fatalf("going back to a changed copy: %v", err)
	}
	if got := readFile(t, m.InstallExe()); got != "Linker 0.8.0" {
		t.Errorf("program holds %q", got)
	}
	if _, err := m.ReadPrevious(); err == nil {
		t.Error("the changed copy is still offered")
	}
}

// TestForgetMachinePrevious removes the kept version and its note.
func TestForgetMachinePrevious(t *testing.T) {
	l := installedForAllUsers(t)
	m := l.Machine
	good := download(t, "v0.9.0", "Linker 0.9.0")
	if err := asInstaller(t, func() error {
		return applyUpdate(l, UpdateArgs{Step: StepApply, File: good, Version: "v0.9.0"}, releaseSums(t, "v0.9.0", "Linker 0.9.0"))
	}); err != nil {
		t.Fatalf("applyUpdate: %v", err)
	}
	if err := asInstaller(t, func() error { return forgetMachinePrevious(l) }); err != nil {
		t.Fatalf("forgetMachinePrevious: %v", err)
	}
	if _, err := m.ReadPrevious(); err == nil {
		t.Error("previous still there")
	}
	if err := asInstaller(t, func() error { return rollbackMachine(l) }); !errors.Is(err, errNoPrevious) {
		t.Errorf("going back with nothing kept: %v", err)
	}
}

// TestApplyUpdateRefusesUnsafeStaging: a staging folder someone else made
// stops the update before anything is copied into it.
func TestApplyUpdateRefusesUnsafeStaging(t *testing.T) {
	l := installedForAllUsers(t)
	m := l.Machine
	makeDir(t, m.StagingDir(), "O:BAG:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FA;;;BU)")
	good := download(t, "v0.9.0", "Linker 0.9.0")
	err := asInstaller(t, func() error {
		return applyUpdate(l, UpdateArgs{Step: StepApply, File: good, Version: "v0.9.0"}, releaseSums(t, "v0.9.0", "Linker 0.9.0"))
	})
	if ExitCode(err) != ExitUnsafeFolder {
		t.Fatalf("an unsafe staging folder: %v", err)
	}
	if got := readFile(t, m.InstallExe()); got != "Linker 0.8.0" {
		t.Errorf("program holds %q", got)
	}
	_ = os.RemoveAll(m.StagingDir())
}

// TestSumsClientTrustsMachineRootsOnly: the client that fetches
// SHA256SUMS trusts the computer's root stores only, so a server whose
// certificate no such root signed is refused.
func TestSumsClientTrustsMachineRootsOnly(t *testing.T) {
	roots, err := machineRoots()
	if err != nil {
		t.Fatalf("machineRoots: %v", err)
	}
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte("sums"))
	}))
	defer srv.Close()
	_, err = sumsClient(nil, roots).Get(srv.URL)
	var unknown x509.UnknownAuthorityError
	if !errors.As(err, &unknown) {
		t.Fatalf("a server no machine root signed: %v", err)
	}
}

// TestApplyUpdateTakesLocalFilesOnly: only a regular file on a fixed
// local drive is read; every other path gets the same answer, before
// anything is opened.
func TestApplyUpdateTakesLocalFilesOnly(t *testing.T) {
	l := installedForAllUsers(t)
	good := download(t, "v0.9.0", "Linker 0.9.0")
	dir := t.TempDir()
	for _, file := range []string{
		`\\127.0.0.1\c$\Linker_v0.9.0_windows_amd64.exe`,
		`\\?\` + good,
		`\\.\` + good,
		`//127.0.0.1/c$/Linker_v0.9.0_windows_amd64.exe`,
		filepath.Join(dir, "missing.exe"),
		dir,
	} {
		err := asInstaller(t, func() error {
			return applyUpdate(l, UpdateArgs{Step: StepApply, File: file, Version: "v0.9.0"}, releaseSums(t, "v0.9.0", "Linker 0.9.0"))
		})
		if ExitCode(err) != ExitChecksum {
			t.Errorf("%s: %v", file, err)
		}
	}
	if got := readFile(t, l.Machine.InstallExe()); got != "Linker 0.8.0" {
		t.Errorf("program holds %q", got)
	}
}

// TestRollbackOnlyFromTheVersionItReplaced: the kept copy is put back only
// while the program installed is the one that replaced it.
func TestRollbackOnlyFromTheVersionItReplaced(t *testing.T) {
	l := installedForAllUsers(t)
	m := l.Machine
	good := download(t, "v0.9.0", "Linker 0.9.0")
	if err := asInstaller(t, func() error {
		return applyUpdate(l, UpdateArgs{Step: StepApply, File: good, Version: "v0.9.0"}, releaseSums(t, "v0.9.0", "Linker 0.9.0"))
	}); err != nil {
		t.Fatalf("applyUpdate: %v", err)
	}
	writeFile(t, m.InstallExe(), "Linker 0.9.5") // installed some other way
	if err := asInstaller(t, func() error { return rollbackMachine(l) }); ExitCode(err) != ExitNoPrevious {
		t.Fatalf("going back from another version: %v", err)
	}
	if got := readFile(t, m.InstallExe()); got != "Linker 0.9.5" {
		t.Errorf("program holds %q", got)
	}
}

// TestApplyUpdateRefusesLinkedFolders: a folder on the way to the update
// that is a junction (which needs no privileges to make) is not followed,
// wherever it leads.
func TestApplyUpdateRefusesLinkedFolders(t *testing.T) {
	l := installedForAllUsers(t)
	good := download(t, "v0.9.0", "Linker 0.9.0")
	link := filepath.Join(t.TempDir(), "updates")
	if out, err := exec.Command("cmd", "/c", "mklink", "/J", link, filepath.Dir(good)).CombinedOutput(); err != nil {
		t.Fatalf("mklink /J: %v: %s", err, out)
	}
	t.Cleanup(func() { os.Remove(link) })
	file := filepath.Join(link, filepath.Base(good))
	if _, err := os.Stat(file); err != nil {
		t.Fatalf("the junction does not lead to the update: %v", err)
	}
	err := asInstaller(t, func() error {
		return applyUpdate(l, UpdateArgs{Step: StepApply, File: file, Version: "v0.9.0"}, releaseSums(t, "v0.9.0", "Linker 0.9.0"))
	})
	if ExitCode(err) != ExitChecksum {
		t.Fatalf("an update reached through a junction: %v", err)
	}
	if got := readFile(t, l.Machine.InstallExe()); got != "Linker 0.8.0" {
		t.Errorf("program holds %q", got)
	}
	// The same file by its real path is installed.
	if err := asInstaller(t, func() error {
		return applyUpdate(l, UpdateArgs{Step: StepApply, File: good, Version: "v0.9.0"}, releaseSums(t, "v0.9.0", "Linker 0.9.0"))
	}); err != nil {
		t.Fatalf("by its real path: %v", err)
	}
}
