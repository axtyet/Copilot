//go:build !darwin && !windows

package main

import (
	"os"
	"os/exec"
	"syscall"
)

// relaunchCommand starts a new Linker that outlives this one.
func relaunchCommand(exe, _ string) *exec.Cmd {
	cmd := exec.Command(exe, os.Args[1:]...)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	return cmd
}
