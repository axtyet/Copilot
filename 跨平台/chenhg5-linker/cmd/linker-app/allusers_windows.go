//go:build windows

package main

import (
	"errors"
	"fmt"
	"log"
	"os"
	"time"

	"github.com/chenhg5/linker/internal/elevation"
	"github.com/chenhg5/linker/internal/wininstall"
	"golang.org/x/sys/windows"
)

// allUsersWait is how long the elevated install or uninstall may take,
// once the administrator prompt is answered.
const allUsersWait = 2 * time.Minute

// dispatchInstallAllUsers is `Linker.exe --install-all-users`
// (docs/design-windows-all-users.md): it installs this Linker in Program
// Files for every account and exits, without a window or the daemon. An
// administrator (or a deployment tool) runs it without a prompt;
// otherwise it asks for administrator rights once. --dry-run says what it
// would do; --quiet shows no dialog, and the exit code says how it went.
// Each person moves to the all-users program when their Linker next
// starts. The preview build is never installed and ignores it.
func dispatchInstallAllUsers(args []string) (bool, int) {
	if isPreview() || !wininstall.IsInstallAllUsersArgs(args) {
		return false, 0
	}
	systemDLLsOnly()
	quiet := containsString(args, wininstall.QuietArg)
	exe, err := os.Executable()
	if err != nil {
		return true, reportAllUsers(quiet, wininstall.ExitFailed, err.Error())
	}
	if containsString(args, wininstall.DryRunArg) {
		p := wininstall.PlanAllUsers(exe)
		msg := fmt.Sprintf("Installing for everyone on this computer would put:\n\nLinker in %s\n", p.Exe)
		msg += fmt.Sprintf("a Start menu shortcut for everyone in %s\nan uninstall entry in %s\nshared state in %s\n\nNothing was changed.", p.Shortcut, p.UninstallKey, p.StateDir)
		log.Print(msg)
		if !quiet {
			nativeAlert(appName(), msg)
		}
		return true, wininstall.ExitOK
	}
	code, err := installAllUsers(exe, args)
	if errors.Is(err, elevation.ErrCancelled) {
		log.Printf("install for all users: %v", err)
		return true, wininstall.ExitFailed // the person said no: nothing to tell them
	}
	if err != nil {
		return true, reportAllUsers(quiet, wininstall.ExitFailed, err.Error())
	}
	if code != wininstall.ExitOK {
		return true, reportAllUsers(quiet, int(code), wininstall.ExitMessage(code, wininstall.DefaultMachineLayout()))
	}
	if !quiet {
		nativeAlert(appName(), "Linker is installed for everyone on this computer. Each person's Linker moves there when it next starts; their settings stay their own.")
	}
	return true, wininstall.ExitOK
}

// installAllUsers runs the install as administrator: here when this
// process already is one, else in an elevated copy of this executable
// with the same arguments. UAC dismissed is elevation.ErrCancelled.
func installAllUsers(exe string, args []string) (uint32, error) {
	if elevation.IsElevated() {
		err := wininstall.InstallAllUsers(exe)
		if err != nil {
			log.Printf("install for all users: %v", err)
		}
		return uint32(wininstall.ExitCode(err)), nil
	}
	// The elevated copy answers only with its exit code: this process
	// shows the outcome, once.
	if !containsString(args, wininstall.QuietArg) {
		args = append(append([]string(nil), args...), wininstall.QuietArg)
	}
	return runElevatedAndWait(args, allUsersWait)
}

// InstallForAllUsers installs the running Linker for everyone (Settings),
// asking for administrator rights. On success the caller restarts Linker
// from the all-users program.
func InstallForAllUsers() error {
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	code, err := installAllUsers(exe, []string{wininstall.InstallAllUsersArg, wininstall.QuietArg})
	if err != nil {
		return err
	}
	if code != wininstall.ExitOK {
		return errors.New(wininstall.ExitMessage(code, wininstall.DefaultMachineLayout()))
	}
	return nil
}

func reportAllUsers(quiet bool, code int, msg string) int {
	log.Printf("install for all users: %s", msg)
	if !quiet {
		nativeAlert(appName(), msg)
	}
	return code
}

// dispatchMachineUninstall is the elevated part of an all-users uninstall,
// started by the person's `--uninstall` (uninstallAllUsers). It reports
// only through its exit code.
func dispatchMachineUninstall(args []string) (bool, int) {
	if isPreview() || !wininstall.IsMachineUninstallArgs(args) {
		return false, 0
	}
	if !elevation.IsElevated() {
		return true, wininstall.ExitFailed
	}
	systemDLLsOnly()
	exe, err := os.Executable()
	if err != nil {
		return true, wininstall.ExitFailed
	}
	err = machineUninstall(exe, wininstall.RequesterPID(args))
	if err != nil {
		log.Printf("uninstall for all users: %v", err)
	}
	return true, wininstall.ExitCode(err)
}

// dispatchUpdateStep is an elevated update step of Linker installed for
// everyone: --apply-update, --rollback or --forget-previous, started by a
// person's Linker (installAllUsersUpdate, allUsersInstall). It runs only
// as the installed program, elevated, and reports only through its exit
// code.
func dispatchUpdateStep(args []string) (bool, int) {
	if isPreview() {
		return false, 0
	}
	a, err := wininstall.ParseUpdateArgs(args)
	if a.Step == wininstall.NoUpdateStep {
		return false, 0
	}
	if err != nil {
		log.Printf("update for all users: %v", err)
		return true, wininstall.ExitFailed
	}
	exe, err := os.Executable()
	if err != nil || !elevation.IsElevated() || !wininstall.RunsForAllUsers(exe) {
		return true, wininstall.ExitFailed
	}
	systemDLLsOnly()
	err = wininstall.RunUpdateStep(a)
	if err != nil {
		log.Printf("update for all users: %v", err)
	}
	return true, wininstall.ExitCode(err)
}

// machineUninstall removes the all-users install (elevated), and with it
// the app block's filters, as a per-user uninstall does. The Linker
// Helper stays (docs/design-windows-all-users.md): another account's
// per-user Linker may use it; `--uninstall-helper` removes it.
func machineUninstall(exe string, requester uint32) error {
	return wininstall.UninstallMachine(exe, requester, func() {
		clearAppBlock(exe)
	})
}

// uninstallAllUsers is `--uninstall` run from the all-users program: the
// person's own part first (their running Linker quits, their system
// proxy, login item and CLI shim), then the machine part as
// administrator. Everyone's data folders stay.
func uninstallAllUsers(exe, home string, quiet bool) error {
	systemDLLsOnly()
	listen, err := quitRunning(home)
	if err != nil {
		return err
	}
	if listen == "" {
		listen = savedListen(home)
	}
	if off, err := wininstall.DisableProxyIfLinkers(listen); err != nil {
		log.Printf("uninstall: system proxy: %v", err)
	} else if off {
		log.Printf("uninstall: turned off Linker's system proxy")
	}
	l := wininstall.DefaultLayout(home)
	if _, err := wininstall.RemoveLoginItemIfOurs(l, exe); err != nil {
		log.Printf("uninstall: login item: %v", err)
	}
	if _, err := wininstall.RemoveCLIShimIfOurs(l); err != nil {
		log.Printf("uninstall: CLI shim: %v", err)
	}
	if elevation.IsElevated() {
		return machineUninstall(exe, 0)
	}
	code, err := runElevatedAndWait(wininstall.MachineUninstallArgs(os.Getpid()), allUsersWait)
	if err != nil {
		return err
	}
	if code != wininstall.ExitOK {
		return errors.New(wininstall.ExitMessage(code, wininstall.DefaultMachineLayout()))
	}
	return nil
}

// installScope is how this app is installed, for GET /v1/app: "user",
// "all-users", or "" for the preview build, which is never installed.
func installScope() string {
	if isPreview() {
		return ""
	}
	exe, err := os.Executable()
	if err != nil {
		return ""
	}
	if wininstall.RunsForAllUsers(exe) {
		return "all-users"
	}
	return "user"
}

// systemDLLsOnly makes this process load DLLs it asks for by name from
// system32 only. The install runs elevated from wherever Linker was
// downloaded, so nothing in that folder is loaded in its place.
func systemDLLsOnly() {
	if err := windows.SetDefaultDllDirectories(windows.LOAD_LIBRARY_SEARCH_SYSTEM32); err != nil {
		log.Printf("DLL search: %v", err)
	}
}

func containsString(args []string, s string) bool {
	for _, a := range args {
		if a == s {
			return true
		}
	}
	return false
}
