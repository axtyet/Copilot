package main

import (
	"log"
	"os"
	"path/filepath"
	"runtime"
)

// installCLI links the `linker` CLI shipped inside the app bundle into
// ~/.local/bin, so agents on this machine can drive the app. An existing
// file that is not our link is left alone.
func installCLI() {
	if runtime.GOOS != "darwin" {
		return
	}
	exe, err := os.Executable()
	if err != nil {
		return
	}
	src := filepath.Join(filepath.Dir(exe), "..", "Resources", "linker")
	if _, err := os.Stat(src); err != nil {
		return // not running from a bundle
	}
	src, _ = filepath.Abs(src)
	home, err := os.UserHomeDir()
	if err != nil {
		return
	}
	dir := filepath.Join(home, ".local", "bin")
	dst := filepath.Join(dir, cliLinkName())
	if cur, err := os.Readlink(dst); err == nil {
		if cur == src {
			return
		}
		if filepath.Base(filepath.Dir(filepath.Dir(cur))) != "Contents" {
			return // someone else's link
		}
		_ = os.Remove(dst) // an older bundle location
	} else if _, err := os.Lstat(dst); err == nil {
		return // a real file: leave it
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return
	}
	if err := os.Symlink(src, dst); err != nil {
		log.Printf("install CLI: %v", err)
		return
	}
	log.Printf("installed CLI: %s -> %s", dst, src)
}
