package wininstall

import (
	"errors"
	"path/filepath"
	"strconv"
	"strings"
)

// MachineLayout is where Linker installed for all users of the computer
// lives (docs/design-windows-all-users.md): the program in Program Files,
// shared state in ProgramData, the common Start menu and an HKLM
// uninstall entry. The folders are inputs so tests can supply their own.
type MachineLayout struct {
	ProgramFiles   string // %ProgramFiles%
	ProgramData    string // %ProgramData%
	CommonPrograms string // the common Start menu's Programs folder

	// UninstallKeyPath is the HKLM key of the uninstall entry; empty means
	// the usual one for AppName.
	UninstallKeyPath string

	// checkRoots has the install check Program Files and ProgramData
	// themselves (their owner, and that they are not links). Tests use
	// temporary folders, which their creator owns, and leave it off.
	checkRoots bool
}

// Valid reports whether the layout has the folders the install needs.
func (m MachineLayout) Valid() bool {
	return m.ProgramFiles != "" && m.ProgramData != "" && m.CommonPrograms != ""
}

// InstallDir is C:\Program Files\Linker. The Linker Helper's service
// program lives here too (localpipe.ServiceLocation).
func (m MachineLayout) InstallDir() string {
	return filepath.Join(m.ProgramFiles, AppName)
}

// InstallExe is C:\Program Files\Linker\Linker.exe.
func (m MachineLayout) InstallExe() string {
	return filepath.Join(m.InstallDir(), ExeName)
}

// DataRoot is %ProgramData%\Linker. The Linker Helper keeps its data below
// it and requires it to be readable by administrators only.
func (m MachineLayout) DataRoot() string {
	return filepath.Join(m.ProgramData, AppName)
}

// StateDir is %ProgramData%\Linker\App: what the all-users install keeps
// for everyone (the previous version, the update being installed).
// Administrators write it; everyone can read it.
func (m MachineLayout) StateDir() string {
	return filepath.Join(m.DataRoot(), "App")
}

// StartMenuShortcut is the common Start menu entry, shown to every account.
func (m MachineLayout) StartMenuShortcut() string {
	return filepath.Join(m.CommonPrograms, AppName+".lnk")
}

// UninstallKey is the HKLM key of the all-users uninstall entry.
func (m MachineLayout) UninstallKey() string {
	if m.UninstallKeyPath != "" {
		return m.UninstallKeyPath
	}
	return `Software\Microsoft\Windows\CurrentVersion\Uninstall\` + AppName
}

// Placement is which install a Linker executable belongs to.
type Placement int

const (
	// PlaceElsewhere: neither install (a download, a copy somewhere).
	PlaceElsewhere Placement = iota
	// PlacePerUser: %LOCALAPPDATA%\Programs\Linker\Linker.exe.
	PlacePerUser
	// PlaceAllUsers: C:\Program Files\Linker\Linker.exe.
	PlaceAllUsers
)

func (p Placement) String() string {
	switch p {
	case PlacePerUser:
		return "user"
	case PlaceAllUsers:
		return "all-users"
	}
	return "elsewhere"
}

// placement tells which install exe belongs to.
func placement(l Layout, exe string) Placement {
	switch {
	case l.Machine.Valid() && SamePath(exe, l.Machine.InstallExe()):
		return PlaceAllUsers
	case l.Valid() && SamePath(exe, l.InstallExe()):
		return PlacePerUser
	}
	return PlaceElsewhere
}

// startStep is what a starting Linker does about its installation.
type startStep int

const (
	// startPerUser: the per-user install as before (#294): copy this
	// executable there when it runs from elsewhere.
	startPerUser startStep = iota
	// startAllUsersHere: this is the all-users program. Only the person's
	// own parts are set up (their CLI shim, their login item), and a
	// per-user install left from before is removed.
	startAllUsersHere
	// startMoveToAllUsers: an all-users install exists and this Linker is
	// a per-user copy or a download. The person moves to the all-users
	// program, which is started instead, and the per-user install is
	// removed. All-users wins even when this copy is newer: that version
	// is offered as an update of the all-users program.
	startMoveToAllUsers
)

// chooseStartStep decides from where this Linker runs and whether an
// all-users install exists.
func chooseStartStep(where Placement, allUsersInstalled bool) startStep {
	switch {
	case where == PlaceAllUsers:
		return startAllUsersHere
	case allUsersInstalled:
		return startMoveToAllUsers
	}
	return startPerUser
}

// Process is a running program, as the uninstall sees it.
type Process struct {
	PID     uint32
	Session uint32
	Image   string // full path of its executable, or unknownLinker
}

// unknownLinker is the Image of a process named Linker.exe whose path
// cannot be read: it may be the all-users program, so it counts as one.
const unknownLinker = "?"

// othersRunning lists the processes, other than this one (self) and the
// Linker that asked for the uninstall (requester), that run exe. The
// all-users uninstall stops while there are any: another person's Linker
// still running would leave their system proxy pointing at a closed port.
func othersRunning(procs []Process, exe string, self, requester uint32) []Process {
	return running(procs, self, requester, func(image string) bool { return SamePath(image, exe) })
}

// linkersRunning is every Linker.exe running but self and requester,
// wherever it runs from: a per-user Linker that has not moved to the
// all-users program yet may use the Linker Helper too.
func linkersRunning(procs []Process, self, requester uint32) []Process {
	return running(procs, self, requester, func(image string) bool { return strings.EqualFold(filepath.Base(image), ExeName) })
}

func running(procs []Process, self, requester uint32, match func(string) bool) []Process {
	var out []Process
	for _, p := range procs {
		if p.PID == self || (requester != 0 && p.PID == requester) {
			continue
		}
		if p.Image == unknownLinker || (p.Image != "" && match(p.Image)) {
			out = append(out, p)
		}
	}
	return out
}

// Arguments of the all-users install, beside --uninstall.
const (
	// InstallAllUsersArg installs this executable for all users. Run by an
	// administrator (or a deployment tool) it asks nothing; otherwise it
	// asks for administrator rights once.
	InstallAllUsersArg = "--install-all-users"
	// QuietArg: no dialogs; the exit code says how it went (deployment).
	QuietArg = "--quiet"
	// DryRunArg: say what would be done, and do nothing.
	DryRunArg = "--dry-run"
	// machineUninstallArg is the elevated part of an all-users uninstall,
	// started by the person's `--uninstall`. requesterArg names that
	// Linker's process, which is expected to be running.
	machineUninstallArg = "--uninstall-machine"
	requesterArg        = "--requester"
)

// Exit codes of the elevated steps, which report back only through them.
const (
	ExitOK            = 0
	ExitFailed        = 1
	ExitOthersRunning = 3 // another person's Linker still runs
	ExitNewerThere    = 4 // a newer Linker is already installed for all users
	ExitUnsafeFolder  = 5 // a folder exists that Linker did not create
)

// IsInstallAllUsersArgs reports whether the command line asks to install
// for all users.
func IsInstallAllUsersArgs(args []string) bool { return containsArg(args, InstallAllUsersArg) }

// IsMachineUninstallArgs reports whether the command line is the elevated
// part of an all-users uninstall.
func IsMachineUninstallArgs(args []string) bool { return containsArg(args, machineUninstallArg) }

// MachineUninstallArgs is the elevated part's command line.
func MachineUninstallArgs(requester int) []string {
	return []string{machineUninstallArg, requesterArg, strconv.Itoa(requester)}
}

// RequesterPID reads --requester from args (0 when absent or invalid).
func RequesterPID(args []string) uint32 {
	for i, a := range args {
		if a == requesterArg && i+1 < len(args) {
			n, err := strconv.ParseUint(args[i+1], 10, 32)
			if err != nil {
				return 0
			}
			return uint32(n)
		}
	}
	return 0
}

// LogFile is where the elevated steps write what they did, for everyone
// to read: %ProgramData%\Linker\App\install.log.
func (m MachineLayout) LogFile() string {
	return filepath.Join(m.StateDir(), "install.log")
}

// ExitMessage is what the person is told for an elevated step's exit code.
func ExitMessage(code uint32, m MachineLayout) string {
	switch code {
	case ExitOK:
		return ""
	case ExitOthersRunning:
		return "Linker is still running for another account on this computer. Ask them to quit Linker (tray icon → Quit), then try again."
	case ExitNewerThere:
		return "A newer Linker is already installed for everyone on this computer, in " + m.InstallDir() + "."
	case ExitUnsafeFolder:
		return "A folder Linker needs already exists, and Linker did not create it: " + m.InstallDir() + " or " + m.DataRoot() + ". An administrator can remove it; then try again."
	}
	if msg := updateMessage(code); msg != "" {
		return msg
	}
	return "Linker could not finish this for everyone on the computer. Details: " + m.LogFile()
}

// CheckElevatedEnv is checked first by every elevated step (install,
// uninstall, update for all users): it refuses to run with settings from
// the caller's environment that change how Go's checks behave, such as
// GODEBUG, which can turn on older TLS behaviour.
func CheckElevatedEnv(getenv func(string) string) error {
	if getenv("GODEBUG") != "" {
		return errors.New("the steps for all users do not run with GODEBUG set; start Linker without it")
	}
	return nil
}
