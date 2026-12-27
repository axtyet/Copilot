//go:build !windows

package main

import (
	"log"
	"os"
	"os/exec"
	"os/signal"
	"syscall"
	"time"

	"github.com/chenhg5/linker/internal/appshell"
)

// guardCommand is the /bin/sh guardian, in a session of its own so it
// outlives Linker and a signal to Linker's process group.
func guardCommand(exe string) *exec.Cmd {
	cmd := appshell.GuardCommand(appshell.GuardMinUp, crashRelaunch(exe))
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	return cmd
}

// disarmOnSignal: SIGTERM, SIGINT and SIGHUP are someone ending Linker on
// purpose (kill, Ctrl-C in a terminal, the end of the session). Disarm the
// guardian and quit properly, which saves the settings and restores the
// system proxy: Wails does that itself for SIGTERM and SIGINT, quit does for
// SIGHUP. A quit that hangs ends after quitDeadline, the same signal again
// ends Linker at once. SIGKILL cannot be caught: a Linker killed that way, like
// one that crashed, is started again.
func disarmOnSignal(quit func()) {
	c := make(chan os.Signal, 2)
	signal.Notify(c, syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)
	go func() {
		sig := <-c
		appGuard.Disarm()
		// OnShutdown has the same deadline, but needs a UI thread that
		// still answers to get there.
		time.AfterFunc(quitDeadline, func() {
			log.Printf("quit: not done %v after %v; exiting", quitDeadline, sig)
			exitApp(0)
		})
		if sig == syscall.SIGHUP {
			go quit()
		}
		// The end of a session sends SIGHUP right after SIGTERM: only the
		// same signal again means someone will not wait.
		for again := range c {
			if again == sig {
				exitApp(0)
			}
		}
	}()
}
