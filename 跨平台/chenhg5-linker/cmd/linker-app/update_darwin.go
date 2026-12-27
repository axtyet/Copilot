package main

import (
	"os"
	"path/filepath"
	"strings"

	"github.com/chenhg5/linker/internal/daemon"
	"github.com/chenhg5/linker/internal/update"
)

// installUpdate replaces this app with the release DMG's, or with a kept
// Linker.app when going back a version, and restarts.
func installUpdate(file string) error {
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	bundle := filepath.Clean(filepath.Join(filepath.Dir(exe), "..", ".."))
	install := update.InstallMac
	if strings.HasSuffix(file, ".app") {
		install = update.InstallMacApp
	}
	if err := install(file, bundle, os.Getpid(), "dev.linker.app", true); err != nil {
		return err
	}
	go quitForUpdate()
	return nil
}

// updateInstaller is how this app installs a downloaded update.
func updateInstaller() func(string) error { return installUpdate }

// sharedInstall: only Windows installs Linker for everyone on a computer.
func sharedInstall() daemon.SharedInstall { return nil }
