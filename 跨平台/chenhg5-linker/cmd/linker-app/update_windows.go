package main

import (
	"os"

	"github.com/chenhg5/linker/internal/update"
)

// installUpdate replaces this app's .exe with the downloaded one and restarts.
func installUpdate(newExe string) error {
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	if err := update.InstallWindows(newExe, exe, os.Getpid(), true); err != nil {
		return err
	}
	go quitForUpdate()
	return nil
}

// updateInstaller is how this app installs a downloaded update.
func updateInstaller() func(string) error { return installUpdate }
