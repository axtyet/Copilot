//go:build windows

package wininstall

import (
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unsafe"

	"github.com/Microsoft/go-winio"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"

	"github.com/chenhg5/linker/internal/autostart"
	"github.com/chenhg5/linker/internal/update"
	"github.com/chenhg5/linker/internal/version"
)

// ErrNewerThere: a newer Linker is already installed for all users; an
// install never replaces it with an older one.
var ErrNewerThere = errors.New("a newer Linker is already installed for all users")

// ErrOthersRunning: another person's Linker still runs the all-users
// program, so it is not removed under them.
var ErrOthersRunning = errors.New("Linker is still running for another account")

// ExitCode is the exit code an elevated step reports err with.
func ExitCode(err error) int {
	switch {
	case err == nil:
		return ExitOK
	case errors.Is(err, ErrOthersRunning):
		return ExitOthersRunning
	case errors.Is(err, ErrNewerThere):
		return ExitNewerThere
	case errors.Is(err, errUnsafeFolder):
		return ExitUnsafeFolder
	case errors.Is(err, update.ErrChecksum):
		return ExitChecksum
	case errors.Is(err, errNotNewer):
		return ExitNotNewer
	case errors.Is(err, errNoPrevious):
		return ExitNoPrevious
	}
	return ExitFailed
}

// AllUsersPlan is what installing for all users does, for --dry-run.
type AllUsersPlan struct {
	Exe, Shortcut, UninstallKey, StateDir string
}

// PlanAllUsers says where an all-users install of src goes.
func PlanAllUsers(src string) AllUsersPlan {
	m := DefaultMachineLayout()
	return AllUsersPlan{Exe: m.InstallExe(), Shortcut: m.StartMenuShortcut(), UninstallKey: `HKLM\` + m.UninstallKey(), StateDir: m.StateDir()}
}

// InstalledForAllUsers reports whether Linker is installed for all users
// of this computer.
func InstalledForAllUsers() bool {
	l := Layout{Machine: DefaultMachineLayout()}
	return l.allUsersInstalled()
}

// RunsForAllUsers reports whether exe is the all-users program.
func RunsForAllUsers(exe string) bool {
	return placement(Layout{Machine: DefaultMachineLayout()}, exe) == PlaceAllUsers
}

// allUsersInstalled: the all-users program is there and is Linker's (it
// carries Linker's version).
func (l Layout) allUsersInstalled() bool {
	if !l.Machine.Valid() {
		return false
	}
	_, have := l.versions(l.Machine.InstallExe())
	return have != ""
}

// InstallAllUsers installs src (this running Linker) in Program Files for
// every account on the computer. It runs elevated. It creates the folders
// admin-only, copies the program (never over a newer one, nor while
// another account runs it), and writes the common Start menu shortcut and the HKLM
// uninstall entry. It touches nothing of any one person's: their part
// (moving from a per-user install) happens when their Linker next starts
// (ensureInstalled).
func InstallAllUsers(src string) error {
	if err := CheckElevatedEnv(os.Getenv); err != nil {
		return err
	}
	l := Layout{Machine: DefaultMachineLayout()}
	return installAllUsers(l, src)
}

func installAllUsers(l Layout, src string) error {
	m := l.Machine
	if !m.Valid() {
		return errors.New("the Program Files and ProgramData folders cannot be found")
	}
	if !windows.GetCurrentProcessToken().IsElevated() {
		return errors.New("installing for all users needs administrator rights")
	}
	return winio.RunWithPrivilege("SeRestorePrivilege", func() (result error) {
		locks, err := machineFolders(m)
		if err != nil {
			return err
		}
		defer locks.close()
		defer func() { machineLog(m, "install for all users from %s: %v", src, result) }()

		running, have := l.versions(m.InstallExe())
		switch chooseInstallStep(running, have) {
		case stepNewer:
			return fmt.Errorf("%w (%s, this is %s)", ErrNewerThere, have, running)
		case stepCopy:
			// TODO(signed builds): copy from a handle opened when this
			// process starts and checked to be its own running image,
			// not from the path, once Windows builds are code-signed.
			if have != "" {
				procs, err := listProcesses()
				if err != nil {
					return fmt.Errorf("list running programs: %w", err)
				}
				if others := othersRunning(procs, m.InstallExe(), uint32(os.Getpid()), 0); len(others) > 0 {
					return fmt.Errorf("%w (%d)", ErrOthersRunning, len(others))
				}
			}
			if err := copyFile(src, m.InstallExe()); err != nil {
				return fmt.Errorf("copy Linker to %s: %w", m.InstallExe(), err)
			}
		}
		if err := os.MkdirAll(m.CommonPrograms, 0o755); err != nil {
			return err
		}
		if err := writeShortcut(m.StartMenuShortcut(), m.InstallExe(), m.InstallDir()); err != nil {
			return fmt.Errorf("Start menu shortcut: %w", err)
		}
		if err := writeMachineUninstallEntry(m, running); err != nil {
			return fmt.Errorf("uninstall entry: %w", err)
		}
		return nil
	})
}

// machineLog appends a line to %ProgramData%\Linker\App\install.log,
// which everyone can read: an elevated step reports to the person only
// through its exit code. Best effort.
func machineLog(m MachineLayout, format string, args ...any) {
	f, err := os.OpenFile(m.LogFile(), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		return
	}
	defer f.Close()
	fmt.Fprintf(f, "%s %s\n", time.Now().UTC().Format(time.RFC3339), fmt.Sprintf(format, args...))
}

func writeMachineUninstallEntry(m MachineLayout, ver string) error {
	k, _, err := registry.CreateKey(registry.LOCAL_MACHINE, m.UninstallKey(), registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	exe := m.InstallExe()
	if ver == "" {
		ver = version.Version
	}
	for _, v := range []struct{ name, value string }{
		{"DisplayName", AppName},
		{"DisplayVersion", ver},
		{"Publisher", AppName},
		{"InstallLocation", m.InstallDir()},
		{"DisplayIcon", exe + ",0"},
		{"UninstallString", `"` + exe + `" --uninstall`},
		{"QuietUninstallString", `"` + exe + `" --uninstall ` + QuietArg},
	} {
		if err := k.SetStringValue(v.name, v.value); err != nil {
			return err
		}
	}
	for _, v := range []string{"NoModify", "NoRepair"} {
		if err := k.SetDWordValue(v, 1); err != nil {
			return err
		}
	}
	if fi, err := os.Stat(exe); err == nil {
		_ = k.SetDWordValue("EstimatedSize", uint32(max(fi.Size()/1024, 1)))
	}
	return nil
}

func removeMachineUninstallEntry(m MachineLayout) error {
	err := registry.DeleteKey(registry.LOCAL_MACHINE, m.UninstallKey())
	if errors.Is(err, registry.ErrNotExist) {
		return nil
	}
	return err
}

// UninstallMachine is the elevated part of an all-users uninstall, after
// the person's own part (their running Linker quit, their proxy, their
// login item). requester is the Linker that asked for it. It stops when
// another person's Linker still runs the program. It removes the common
// shortcut, the HKLM entry, %ProgramData%\Linker\App and the program,
// but neither the Linker Helper's service and files nor anyone's data
// folder. The folders go when they are left empty.
//
// before runs once nobody else runs Linker, before anything is removed:
// the app removes the app block's filters there, as a per-user uninstall
// does. The Linker Helper stays: another account's Linker may use it.
func UninstallMachine(exe string, requester uint32, before func()) error {
	if err := CheckElevatedEnv(os.Getenv); err != nil {
		return err
	}
	l := Layout{Machine: DefaultMachineLayout()}
	return uninstallMachine(l, exe, requester, listProcesses, before)
}

func uninstallMachine(l Layout, exe string, requester uint32, list func() ([]Process, error), before func()) (result error) {
	m := l.Machine
	if !m.Valid() {
		return errors.New("the Program Files and ProgramData folders cannot be found")
	}
	procs, err := list()
	if err != nil {
		return fmt.Errorf("list running programs: %w", err)
	}
	if others := linkersRunning(procs, uint32(os.Getpid()), requester); len(others) > 0 {
		machineLog(m, "uninstall for all users: Linker still runs in %d other process(es)", len(others))
		return ErrOthersRunning
	}
	locks, err := existingMachineFolders(m)
	if err != nil {
		machineLog(m, "uninstall for all users: %v", err)
		return err
	}
	if before != nil {
		before()
	}
	var errs []error
	if err := os.Remove(m.StartMenuShortcut()); err != nil && !os.IsNotExist(err) {
		errs = append(errs, fmt.Errorf("shortcut: %w", err))
	}
	if err := removeMachineUninstallEntry(m); err != nil {
		errs = append(errs, fmt.Errorf("uninstall entry: %w", err))
	}
	if err := os.RemoveAll(m.StateDir()); err != nil {
		errs = append(errs, fmt.Errorf("%s: %w", m.StateDir(), err))
	}
	// The program and what updates left beside it; the Helper's service
	// program in the same folder stays.
	for _, name := range []string{ExeName + ".new", ExeName + ".old"} {
		_ = os.Remove(filepath.Join(m.InstallDir(), name))
	}
	if err := removeProgram(l, m.InstallExe()); err != nil {
		errs = append(errs, fmt.Errorf("%s: %w", m.InstallExe(), err))
	}
	locks.close()
	_ = os.Remove(m.InstallDir()) // only when empty
	_ = os.Remove(m.DataRoot())   // only when empty
	return errors.Join(errs...)
}

// removeProgram deletes the all-users program. It runs (this process,
// and the Linker that asked), so it is renamed into the temporary folder
// and deleted when Windows next starts; a running program can be renamed
// but not deleted.
func removeProgram(l Layout, exe string) error {
	if err := os.Remove(exe); err == nil || os.IsNotExist(err) {
		return nil
	}
	dst := filepath.Join(l.temp(), fmt.Sprintf("%s%d.exe", removedPrefix, os.Getpid()))
	_ = os.Remove(dst)
	if err := os.Rename(exe, dst); err != nil {
		return err
	}
	p, err := windows.UTF16PtrFromString(dst)
	if err == nil {
		err = windows.MoveFileEx(p, nil, windows.MOVEFILE_DELAY_UNTIL_REBOOT)
	}
	if err != nil {
		log.Printf("uninstall: %s stays until it is deleted: %v", dst, err)
	}
	return nil
}

// listProcesses lists the running programs with their sessions and
// executables. A program whose path cannot be read (another account's,
// without the rights) has an empty Image.
func listProcesses() ([]Process, error) {
	snap, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return nil, err
	}
	defer windows.CloseHandle(snap)
	var e windows.ProcessEntry32
	e.Size = uint32(unsafe.Sizeof(e))
	var out []Process
	for err = windows.Process32First(snap, &e); err == nil; err = windows.Process32Next(snap, &e) {
		p := Process{PID: e.ProcessID}
		_ = windows.ProcessIdToSessionId(p.PID, &p.Session)
		if h, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, p.PID); err == nil {
			buf := make([]uint16, windows.MAX_LONG_PATH)
			n := uint32(len(buf))
			if windows.QueryFullProcessImageName(h, 0, &buf[0], &n) == nil {
				p.Image = windows.UTF16ToString(buf[:n])
			}
			windows.CloseHandle(h)
		} else if strings.EqualFold(windows.UTF16ToString(e.ExeFile[:]), ExeName) {
			// A Linker.exe we may not look at: count it, to be safe.
			p.Image = unknownLinker
		}
		out = append(out, p)
	}
	if !errors.Is(err, windows.ERROR_NO_MORE_FILES) {
		return nil, err
	}
	return out, nil
}

// settleAllUsers is a start of the all-users program: the person's own
// parts. A per-user install left from before goes (its files, its HKCU
// entry, its Start menu shortcut); the login item points here, keeping
// whether it starts hidden. The CLI shim stays the person's own. Best
// effort.
func settleAllUsers(l Layout, exe string) {
	removePerUserInstall(l, "")
	pointLoginItem(l, exe)
}

// moveToAllUsers is a per-user Linker (or a download) starting when an
// all-users install exists: the person moves to it. Their per-user
// install goes, the running copy too when it is that install, and their
// login item points at the all-users program, which the caller starts.
func moveToAllUsers(l Layout, exe string) string {
	running := ""
	if placement(l, exe) == PlacePerUser {
		running = exe
	}
	removePerUserInstall(l, running)
	pointLoginItem(l, l.Machine.InstallExe())
	if removed := update.PruneUpdates(l.UpdatesDir(), ""); len(removed) > 0 {
		log.Printf("install: removed %d old update file(s)", len(removed))
	}
	log.Printf("install: Linker is installed for all users; moving to %s", l.Machine.InstallExe())
	return l.Machine.InstallExe()
}

// removePerUserInstall removes the per-user install's shortcut, its HKCU
// entry and its files. running is the per-user program when this process
// runs it: it is moved aside, as an uninstall does. The CLI shim and the
// data folder stay.
func removePerUserInstall(l Layout, running string) {
	if !l.Valid() {
		return
	}
	if _, err := os.Stat(l.InstallDir()); err != nil {
		return
	}
	if err := os.Remove(l.StartMenuShortcut()); err != nil && !os.IsNotExist(err) {
		log.Printf("install: per-user shortcut: %v", err)
	}
	if err := removeUninstallEntry(l); err != nil {
		log.Printf("install: per-user uninstall entry: %v", err)
	}
	entries, _ := os.ReadDir(l.InstallDir())
	for _, e := range entries {
		p := filepath.Join(l.InstallDir(), e.Name())
		if running != "" && SamePath(p, running) {
			continue
		}
		if err := os.RemoveAll(p); err != nil {
			// The per-user Linker may still be quitting: the next start
			// tries again.
			log.Printf("install: remove %s: %v", p, err)
		}
	}
	if running != "" {
		if err := moveSelfAside(l, running); err != nil {
			log.Printf("install: move %s aside: %v", running, err)
		}
	}
	_ = os.Remove(l.InstallDir())
}

// pointLoginItem points the person's login item at exe, keeping whether it
// starts hidden, when it is on.
func pointLoginItem(l Layout, exe string) {
	if l.noLogin {
		return
	}
	if on, _ := autostart.Enabled(); on {
		if err := autostart.Set(true, exe, loginHidden()); err != nil {
			log.Printf("install: login item: %v", err)
		}
	}
}
