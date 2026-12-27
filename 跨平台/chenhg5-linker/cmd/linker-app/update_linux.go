package main

import (
	"os"

	"github.com/chenhg5/linker/internal/daemon"
	"github.com/chenhg5/linker/internal/update"
)

// updateInstaller: an AppImage replaces itself; a .deb install belongs to
// the package manager, so Linker only says a new version is out and links
// to it.
func updateInstaller() func(string) error {
	if os.Getenv("APPIMAGE") == "" {
		return nil
	}
	return func(newImage string) error {
		if err := update.InstallAppImage(newImage, os.Getenv("APPIMAGE"), os.Getpid(), true); err != nil {
			return err
		}
		go quitForUpdate()
		return nil
	}
}

// sharedInstall: only Windows installs Linker for everyone on a computer.
func sharedInstall() daemon.SharedInstall { return nil }
