package main

import (
	"errors"
	"io"
	"os"
	"path/filepath"

	"github.com/chenhg5/linker/internal/helper"
)

// installHelperLinux installs (or upgrades) the Linker Helper as a systemd
// service with the CLI shipped next to the app; polkit asks for the
// password. An AppImage's files live on a FUSE mount only this user can
// read, so its CLI is copied out first for root to run.
func installHelperLinux() error {
	if !helper.ServiceManager() {
		return errors.New("this system does not run systemd: run `sudo linker helper run` in a terminal and keep it running")
	}
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	cli := filepath.Join(filepath.Dir(exe), cliLinkName())
	if _, err := os.Stat(cli); err != nil {
		return errors.New("the app has no linker CLI next to it to install the helper from")
	}
	if os.Getenv("APPIMAGE") != "" {
		if cli, err = copyOut(cli); err != nil {
			return err
		}
		defer os.Remove(cli)
	}
	return helper.InstallWithPolkit(cli, helperLabel())
}

// copyOut copies the CLI to this user's cache folder, where root can read it.
func copyOut(src string) (string, error) {
	dir, err := os.UserCacheDir()
	if err != nil {
		return "", err
	}
	dir = filepath.Join(dir, cliLinkName(), "helper-install")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", err
	}
	if err := os.Chmod(dir, 0o755); err != nil {
		return "", err
	}
	in, err := os.Open(src)
	if err != nil {
		return "", err
	}
	defer in.Close()
	dst := filepath.Join(dir, cliLinkName())
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o755)
	if err != nil {
		return "", err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		return "", err
	}
	return dst, out.Close()
}
