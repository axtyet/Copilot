package main

import (
	"os"
	"path/filepath"

	"github.com/chenhg5/linker/internal/update"
)

// installUpdate replaces this app with the release DMG's and restarts.
func installUpdate(dmg string) error {
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	bundle := filepath.Clean(filepath.Join(filepath.Dir(exe), "..", ".."))
	if err := update.InstallMac(dmg, bundle, os.Getpid(), "dev.linker.app", true); err != nil {
		return err
	}
	go quitForUpdate()
	return nil
}

// updateInstaller is how this app installs a downloaded update.
func updateInstaller() func(string) error { return installUpdate }
