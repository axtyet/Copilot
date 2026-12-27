package main

import (
	"errors"
	"os"
	"strconv"
	"time"

	"github.com/chenhg5/linker/internal/daemon"
	"github.com/chenhg5/linker/internal/update"
	"github.com/chenhg5/linker/internal/wininstall"
)

// installUpdate replaces this app's .exe with the downloaded one and restarts.
func installUpdate(newExe string) error {
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	if wininstall.RunsForAllUsers(exe) {
		return installAllUsersUpdate(exe, newExe)
	}
	if err := update.InstallWindows(newExe, exe, os.Getpid(), true); err != nil {
		return err
	}
	go quitForUpdate()
	return nil
}

// updateInstaller is how this app installs a downloaded update.
func updateInstaller() func(string) error { return installUpdate }

// installAllUsersUpdate updates Linker installed for everyone
// (docs/design-windows-all-users.md): the installed program, started
// elevated, checks the downloaded update itself and replaces itself; this
// Linker waits for its answer, then restarts from the new program. The
// downloaded file never runs with administrator rights.
func installAllUsersUpdate(exe, newExe string) error {
	ver := wininstall.UpdateFileVersion(newExe)
	if ver == "" {
		return errors.New("the downloaded update is not named as a release")
	}
	proxy := ""
	if home, err := appHome(); err == nil {
		proxy = wininstall.LoopbackProxy(savedListen(home))
	}
	if err := runUpdateStep(wininstall.ApplyUpdateArgs(newExe, ver, proxy)); err != nil {
		return err
	}
	return relaunchSelf(exe)
}

// runUpdateStep runs an elevated update step of the all-users program
// and turns its exit code into an error.
func runUpdateStep(args []string) error {
	code, err := runElevatedAndWait(args, allUsersWait)
	if err != nil {
		return err
	}
	if code != wininstall.ExitOK {
		return errors.New(wininstall.ExitMessage(code, wininstall.DefaultMachineLayout()))
	}
	return nil
}

// relaunchSelf starts the (just replaced) program again and quits this
// one, as after an update.
func relaunchSelf(exe string) error {
	cmd := relaunchCommand(exe, strconv.Itoa(os.Getpid()))
	cmd.Env = append(os.Environ(), restartedEnv+"="+strconv.Itoa(os.Getpid()))
	if err := cmd.Start(); err != nil {
		return err
	}
	_ = cmd.Process.Release()
	go quitForUpdate()
	return nil
}

// allUsersInstall is daemon.SharedInstall for Linker installed for
// everyone on this computer.
type allUsersInstall struct{ exe string }

func (a allUsersInstall) Previous() (string, time.Time, bool) {
	p, err := wininstall.DefaultMachineLayout().ReadPrevious()
	// Offered only while the program installed is the one that replaced
	// it, as the going-back step requires.
	if err != nil || !wininstall.SameVersion(p.To, a.Installed()) {
		return "", time.Time{}, false
	}
	return p.Version, p.At, true
}

func (a allUsersInstall) Rollback() error {
	if err := runUpdateStep(wininstall.RollbackArgs()); err != nil {
		return err
	}
	return relaunchSelf(a.exe)
}

func (a allUsersInstall) ForgetPrevious() error {
	return runUpdateStep(wininstall.ForgetPreviousArgs())
}

func (a allUsersInstall) Installed() string { return wininstall.InstalledVersion() }

// sharedInstall is set when this Linker runs installed for everyone.
func sharedInstall() daemon.SharedInstall {
	if isPreview() {
		return nil
	}
	exe, err := os.Executable()
	if err != nil || !wininstall.RunsForAllUsers(exe) {
		return nil
	}
	return allUsersInstall{exe: exe}
}
