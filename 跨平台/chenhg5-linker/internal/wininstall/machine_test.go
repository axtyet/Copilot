package wininstall

import (
	"path/filepath"
	"reflect"
	"testing"
)

func testMachine(base string) MachineLayout {
	return MachineLayout{
		ProgramFiles:   filepath.Join(base, "Program Files"),
		ProgramData:    filepath.Join(base, "ProgramData"),
		CommonPrograms: filepath.Join(base, "ProgramData", "Start Menu", "Programs"),
	}
}

// TestMachineLayoutPaths: the all-users program sits in Program Files
// beside the Helper's service program, its CLI in a folder of its own
// (linker.exe and Linker.exe are one name on Windows), and the shared
// state in ProgramData\Linker\App, below the Helper's admin-only folder.
func TestMachineLayoutPaths(t *testing.T) {
	m := testMachine("C")
	for name, tc := range map[string][2]string{
		"install dir": {m.InstallDir(), filepath.Join("C", "Program Files", "Linker")},
		"exe":         {m.InstallExe(), filepath.Join("C", "Program Files", "Linker", "Linker.exe")},
		"data root":   {m.DataRoot(), filepath.Join("C", "ProgramData", "Linker")},
		"state":       {m.StateDir(), filepath.Join("C", "ProgramData", "Linker", "App")},
		"log":         {m.LogFile(), filepath.Join("C", "ProgramData", "Linker", "App", "install.log")},
		"shortcut":    {m.StartMenuShortcut(), filepath.Join("C", "ProgramData", "Start Menu", "Programs", "Linker.lnk")},
		"uninstall":   {m.UninstallKey(), `Software\Microsoft\Windows\CurrentVersion\Uninstall\Linker`},
	} {
		if tc[0] != tc[1] {
			t.Errorf("%s: %q, want %q", name, tc[0], tc[1])
		}
	}
	if !m.Valid() || (MachineLayout{ProgramFiles: "x"}).Valid() {
		t.Error("Valid")
	}
}

// TestPlacementAndStartStep: which install a Linker belongs to, and what
// it does on start. The all-users program never copies itself into the
// person's folder; a per-user copy or a download moves to the all-users
// program when there is one, whatever its version; with none, the
// per-user install works as before.
func TestPlacementAndStartStep(t *testing.T) {
	base := t.TempDir()
	l := NewLayout(filepath.Join(base, "Local"), filepath.Join(base, "Roaming"), filepath.Join(base, "User"), filepath.Join(base, "Roaming", "linker"))
	l.Machine = testMachine(base)
	download := filepath.Join(base, "Downloads", "Linker.exe")
	for _, tc := range []struct {
		exe       string
		where     Placement
		installed bool
		want      startStep
	}{
		{l.Machine.InstallExe(), PlaceAllUsers, true, startAllUsersHere},
		{l.InstallExe(), PlacePerUser, true, startMoveToAllUsers},
		{download, PlaceElsewhere, true, startMoveToAllUsers},
		{l.InstallExe(), PlacePerUser, false, startPerUser},
		{download, PlaceElsewhere, false, startPerUser},
	} {
		if got := placement(l, tc.exe); got != tc.where {
			t.Errorf("placement(%s) = %v, want %v", tc.exe, got, tc.where)
		}
		if got := chooseStartStep(tc.where, tc.installed); got != tc.want {
			t.Errorf("chooseStartStep(%v, %v) = %v, want %v", tc.where, tc.installed, got, tc.want)
		}
	}
	// No all-users layout (not Windows, or the folders unreadable): never
	// all-users.
	l.Machine = MachineLayout{}
	if got := placement(l, filepath.Join(base, "Program Files", "Linker", "Linker.exe")); got != PlaceElsewhere {
		t.Errorf("without a machine layout: %v", got)
	}
}

// TestOthersRunning: the uninstall waits only for Linkers other than
// itself and the one that asked for it, running the all-users program.
func TestOthersRunning(t *testing.T) {
	exe := filepath.Join("C", "Program Files", "Linker", "Linker.exe")
	procs := []Process{
		{PID: 10, Session: 1, Image: exe},                                  // this process
		{PID: 11, Session: 1, Image: exe},                                  // the requester
		{PID: 12, Session: 2, Image: exe},                                  // another person
		{PID: 13, Session: 2, Image: filepath.Join("C", "Other", "a.exe")}, // another program
		{PID: 14, Session: 3, Image: ""},                                   // unreadable, not Linker
		{PID: 15, Session: 3, Image: unknownLinker},                        // a Linker.exe we cannot look at
	}
	got := othersRunning(procs, exe, 10, 11)
	if want := []Process{procs[2], procs[5]}; !reflect.DeepEqual(got, want) {
		t.Errorf("othersRunning = %v, want %v", got, want)
	}
	if got := othersRunning(procs, exe, 10, 0); len(got) != 3 {
		t.Errorf("without a requester: %v", got)
	}
}

// TestLinkersRunning: before removing the Linker Helper, the uninstall
// waits for every other Linker, per-user ones included.
func TestLinkersRunning(t *testing.T) {
	procs := []Process{
		{PID: 10, Session: 1, Image: filepath.Join("C", "Program Files", "Linker", "Linker.exe")},          // this process
		{PID: 12, Session: 2, Image: filepath.Join("C", "Users", "b", "Programs", "Linker", "linker.EXE")}, // a per-user Linker
		{PID: 13, Session: 2, Image: filepath.Join("C", "Users", "b", ".local", "bin", "Linkers.exe")},     // another program
		{PID: 15, Session: 3, Image: unknownLinker},
	}
	if got, want := linkersRunning(procs, 10, 0), []Process{procs[1], procs[3]}; !reflect.DeepEqual(got, want) {
		t.Errorf("linkersRunning = %v, want %v", got, want)
	}
}

func TestMachineUninstallArgs(t *testing.T) {
	args := MachineUninstallArgs(4242)
	if !IsMachineUninstallArgs(args) || RequesterPID(args) != 4242 {
		t.Errorf("args %v: requester %d", args, RequesterPID(args))
	}
	for _, bad := range [][]string{{requesterArg}, {requesterArg, "-1"}, {requesterArg, "x"}, {requesterArg, "99999999999"}} {
		if RequesterPID(bad) != 0 {
			t.Errorf("RequesterPID(%v) != 0", bad)
		}
	}
	if !IsInstallAllUsersArgs([]string{"--hidden", InstallAllUsersArg}) || IsInstallAllUsersArgs(nil) {
		t.Error("IsInstallAllUsersArgs")
	}
}

func TestExitMessage(t *testing.T) {
	m := testMachine("C")
	if ExitMessage(ExitOK, m) != "" {
		t.Error("ok has a message")
	}
	for _, c := range []uint32{ExitFailed, ExitOthersRunning, ExitNewerThere, ExitUnsafeFolder, 99} {
		if ExitMessage(c, m) == "" {
			t.Errorf("code %d has no message", c)
		}
	}
}

func TestCheckElevatedEnv(t *testing.T) {
	env := map[string]string{}
	get := func(k string) string { return env[k] }
	if err := CheckElevatedEnv(get); err != nil {
		t.Errorf("a plain environment: %v", err)
	}
	env["GODEBUG"] = "tlsrsakex=1"
	if err := CheckElevatedEnv(get); err == nil {
		t.Error("GODEBUG set, but no error")
	}
}
