//go:build windows

package wininstall

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"golang.org/x/sys/windows/registry"
)

// fakeVersions has the layout read a program's version from its contents
// ("Linker 0.8.0" → "0.8.0"), and run as version running.
func fakeVersions(l *Layout, running string) {
	l.runningVersion = running
	l.readVersion = func(path string) string {
		b, err := os.ReadFile(path)
		if err != nil || !strings.HasPrefix(string(b), "Linker ") {
			return ""
		}
		return strings.TrimPrefix(string(b), "Linker ")
	}
}

// testMachineLayout is an all-users layout in temporary folders, with an
// HKLM uninstall entry of its own, removed afterwards.
func testMachineLayout(t *testing.T) Layout {
	t.Helper()
	m := testMachineRoots(t)
	m.UninstallKeyPath = `Software\Microsoft\Windows\CurrentVersion\Uninstall\LinkerTest-` + strings.ReplaceAll(t.Name(), "/", "-")
	t.Cleanup(func() { _ = registry.DeleteKey(registry.LOCAL_MACHINE, m.UninstallKey()) })
	l := Layout{Machine: m, tempDir: t.TempDir(), noLogin: true}
	return l
}

// TestInstallAndUninstallAllUsers: installing for all users puts the
// program, the common shortcut and the HKLM entry in place, and never
// replaces a newer program. A CLI beside the download is not installed:
// the CLI stays each person's own. The uninstall stops while another
// person's Linker runs it; then it removes everything it installed and
// leaves the Linker Helper's service program alone.
func TestInstallAndUninstallAllUsers(t *testing.T) {
	l := testMachineLayout(t)
	m := l.Machine
	fakeVersions(&l, "0.8.0")
	src := filepath.Join(t.TempDir(), "Linker.exe")
	writeFile(t, src, "Linker 0.8.0")
	writeFile(t, filepath.Join(filepath.Dir(src), "linker-windows-amd64.exe"), "linker-cli")

	if err := asInstaller(t, func() error { return installAllUsers(l, src) }); err != nil {
		t.Fatalf("installAllUsers: %v", err)
	}
	if got := readFile(t, m.InstallExe()); got != "Linker 0.8.0" {
		t.Errorf("program holds %q", got)
	}
	if _, err := os.Stat(filepath.Join(m.InstallDir(), "cli")); !os.IsNotExist(err) {
		t.Errorf("a CLI was installed for everyone: %v", err)
	}
	// The shortcut holds the long path; the temporary folder may be named
	// by its short (8.3) one, so compare the files.
	if sc, err := readShortcut(m.StartMenuShortcut()); err != nil || !sameFile(t, sc.Target, m.InstallExe()) {
		t.Errorf("shortcut: %+v, %v", sc, err)
	}
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, m.UninstallKey(), registry.QUERY_VALUE)
	if err != nil {
		t.Fatalf("uninstall entry: %v", err)
	}
	us, _, _ := k.GetStringValue("UninstallString")
	dv, _, _ := k.GetStringValue("DisplayVersion")
	k.Close()
	if us != `"`+m.InstallExe()+`" --uninstall` || dv != "0.8.0" {
		t.Errorf("uninstall entry: %q, version %q", us, dv)
	}
	if !l.allUsersInstalled() {
		t.Error("not seen as installed for all users")
	}

	// An older Linker never replaces it.
	old := filepath.Join(t.TempDir(), "Linker.exe")
	writeFile(t, old, "Linker 0.7.0")
	l.runningVersion = "0.7.0"
	if err := asInstaller(t, func() error { return installAllUsers(l, old) }); !errors.Is(err, ErrNewerThere) || ExitCode(err) != ExitNewerThere {
		t.Fatalf("older install: %v", err)
	}
	if got := readFile(t, m.InstallExe()); got != "Linker 0.8.0" {
		t.Errorf("an older install replaced the program: %q", got)
	}

	// The Helper's service program shares the folder.
	helperExe := filepath.Join(m.InstallDir(), "LinkerHelper.exe")
	writeFile(t, helperExe, "helper")

	others := func() ([]Process, error) {
		return []Process{{PID: 999999, Session: 7, Image: m.InstallExe()}}, nil
	}
	if err := uninstallMachine(l, m.InstallExe(), 0, others, func() { t.Error("before ran while another person's Linker runs") }); !errors.Is(err, ErrOthersRunning) || ExitCode(err) != ExitOthersRunning {
		t.Fatalf("uninstall with another person's Linker running: %v", err)
	}
	if _, err := os.Stat(m.InstallExe()); err != nil {
		t.Fatal("the program was removed while another person's Linker ran it")
	}
	// Another person's per-user Linker, not moved yet, may use the Helper.
	perUser := func() ([]Process, error) {
		return []Process{{PID: 999998, Session: 8, Image: filepath.Join(t.TempDir(), "Local", "Programs", "Linker", "Linker.exe")}}, nil
	}
	if err := uninstallMachine(l, m.InstallExe(), 0, perUser, func() { t.Error("before ran while a per-user Linker runs") }); !errors.Is(err, ErrOthersRunning) {
		t.Fatalf("uninstall with a per-user Linker running: %v", err)
	}

	none := func() ([]Process, error) { return nil, nil }
	ran := false
	if err := uninstallMachine(l, m.InstallExe(), 0, none, func() { ran = true }); err != nil {
		t.Fatalf("uninstallMachine: %v", err)
	}
	if !ran {
		t.Error("before did not run")
	}
	for _, gone := range []string{m.InstallExe(), m.StartMenuShortcut(), m.StateDir()} {
		if _, err := os.Stat(gone); !os.IsNotExist(err) {
			t.Errorf("%s is still there", gone)
		}
	}
	if _, err := registry.OpenKey(registry.LOCAL_MACHINE, m.UninstallKey(), registry.QUERY_VALUE); err == nil {
		t.Error("the uninstall entry is still there")
	}
	if got := readFile(t, helperExe); got != "helper" {
		t.Error("the Helper's program was touched")
	}
	if _, err := os.Stat(m.DataRoot()); err != nil {
		// Empty once App is gone, so it went too.
		if !os.IsNotExist(err) {
			t.Error(err)
		}
	}
}

// perUserWithMachine is a per-user layout (testLayout) that sees an
// all-users install of version 0.8.0 in temporary folders.
func perUserWithMachine(t *testing.T) Layout {
	t.Helper()
	l := testLayout(t)
	l.Machine = testMachine(t.TempDir())
	l.tempDir = t.TempDir()
	fakeVersions(&l, "0.8.0")
	writeFile(t, l.Machine.InstallExe(), "Linker 0.8.0")
	return l
}

// writePerUserInstall puts a per-user install in place: its program, its
// shortcut and its HKCU entry.
func writePerUserInstall(t *testing.T, l Layout, ver string) {
	t.Helper()
	writeFile(t, l.InstallExe(), "Linker "+ver)
	if err := writeShortcut(l.StartMenuShortcut(), l.InstallExe(), l.InstallDir()); err != nil {
		t.Fatal(err)
	}
	if err := writeUninstallEntry(l); err != nil {
		t.Fatal(err)
	}
}

// TestPerUserMovesToAllUsers: a per-user Linker that finds an all-users
// install starts that instead, even when it is newer itself, and its
// per-user install goes: the program (moved aside, as it runs), the
// shortcut and the HKCU entry. The person's data folder stays.
func TestPerUserMovesToAllUsers(t *testing.T) {
	l := perUserWithMachine(t)
	writePerUserInstall(t, l, "0.9.0")
	l.runningVersion = "0.9.0"
	writeFile(t, filepath.Join(l.Home, "profile.yaml"), "mine")

	to, _, err := ensureInstalled(l, l.InstallExe())
	if err != nil {
		t.Fatalf("ensureInstalled: %v", err)
	}
	if !SamePath(to, l.Machine.InstallExe()) {
		t.Fatalf("starts %q, want the all-users program", to)
	}
	for _, gone := range []string{l.InstallExe(), l.StartMenuShortcut()} {
		if _, err := os.Stat(gone); !os.IsNotExist(err) {
			t.Errorf("%s is still there", gone)
		}
	}
	if _, err := registry.OpenKey(registry.CURRENT_USER, l.UninstallKey(), registry.QUERY_VALUE); err == nil {
		t.Error("the per-user uninstall entry is still there")
	}
	if got := readFile(t, filepath.Join(l.Home, "profile.yaml")); got != "mine" {
		t.Error("the data folder was touched")
	}
}

// TestDownloadMovesToAllUsers: a downloaded Linker started when Linker is
// installed for all users starts that program, and copies nothing into
// the person's folder.
func TestDownloadMovesToAllUsers(t *testing.T) {
	l := perUserWithMachine(t)
	src := filepath.Join(t.TempDir(), "Linker_v0.8.0_windows_amd64.exe")
	writeFile(t, src, "Linker 0.8.0")
	to, _, err := ensureInstalled(l, src)
	if err != nil || !SamePath(to, l.Machine.InstallExe()) {
		t.Fatalf("ensureInstalled: %q, %v", to, err)
	}
	if _, err := os.Stat(l.InstallExe()); !os.IsNotExist(err) {
		t.Error("the download was copied into the person's folder")
	}
}

// TestAllUsersProgramStaysPut: the all-users program never copies itself
// into the person's folder. It removes a per-user install left from
// before, and writes no CLI shim: the CLI stays the person's own.
func TestAllUsersProgramStaysPut(t *testing.T) {
	l := perUserWithMachine(t)
	writePerUserInstall(t, l, "0.7.0")

	to, _, err := ensureInstalled(l, l.Machine.InstallExe())
	if err != nil || to != "" {
		t.Fatalf("ensureInstalled: %q, %v", to, err)
	}
	if _, err := os.Stat(l.InstallDir()); !os.IsNotExist(err) {
		t.Error("the per-user install is still there")
	}
	if _, err := os.Stat(l.CLIShim()); !os.IsNotExist(err) {
		t.Errorf("a CLI shim was written: %v", err)
	}
}

// sameFile reports whether a and b name the same existing file.
func sameFile(t *testing.T, a, b string) bool {
	t.Helper()
	fa, err := os.Stat(a)
	if err != nil {
		t.Log(err)
		return false
	}
	fb, err := os.Stat(b)
	if err != nil {
		t.Log(err)
		return false
	}
	return os.SameFile(fa, fb)
}

// TestUninstallAllUsersChecksFolders: the uninstall removes nothing in a
// folder that is not one Linker made admin-only.
func TestUninstallAllUsersChecksFolders(t *testing.T) {
	l := testMachineLayout(t)
	m := l.Machine
	fakeVersions(&l, "0.8.0")
	src := filepath.Join(t.TempDir(), "Linker.exe")
	writeFile(t, src, "Linker 0.8.0")
	if err := asInstaller(t, func() error { return installAllUsers(l, src) }); err != nil {
		t.Fatalf("installAllUsers: %v", err)
	}
	// App replaced by a folder users may change.
	if err := os.RemoveAll(m.StateDir()); err != nil {
		t.Fatal(err)
	}
	makeDir(t, m.StateDir(), "O:BAG:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FA;;;BU)")
	none := func() ([]Process, error) { return nil, nil }
	err := uninstallMachine(l, m.InstallExe(), 0, none, func() { t.Error("before ran with an unsafe folder") })
	if ExitCode(err) != ExitUnsafeFolder || !strings.Contains(err.Error(), m.StateDir()) {
		t.Fatalf("uninstall with a folder users may change: %v", err)
	}
	if _, err := os.Stat(m.InstallExe()); err != nil {
		t.Error("the program was removed")
	}
	_ = os.RemoveAll(m.StateDir())
}
