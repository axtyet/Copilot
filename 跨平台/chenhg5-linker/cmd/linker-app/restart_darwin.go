package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

// relaunchCommand opens a new instance of this app bundle through Launch
// Services, as an update does, so it gets its Dock and menu bar identity.
// Outside a bundle (a dev build) it runs the binary itself.
func relaunchCommand(exe, pid string) *exec.Cmd {
	bundle := filepath.Clean(filepath.Join(filepath.Dir(exe), "..", ".."))
	if !strings.HasSuffix(bundle, ".app") {
		return exec.Command(exe, os.Args[1:]...)
	}
	return exec.Command("/usr/bin/open", "-n", "--env", restartedEnv+"="+pid, bundle)
}
