package main

import (
	"os"
	"os/exec"
	"syscall"
)

// relaunchCommand starts a new Linker that outlives this one.
func relaunchCommand(exe, _ string) *exec.Cmd {
	cmd := exec.Command(exe, os.Args[1:]...)
	const detachedProcess = 0x00000008
	cmd.SysProcAttr = &syscall.SysProcAttr{CreationFlags: syscall.CREATE_NEW_PROCESS_GROUP | detachedProcess}
	return cmd
}
