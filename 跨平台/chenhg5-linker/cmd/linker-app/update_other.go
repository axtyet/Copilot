//go:build !darwin && !windows && !linux

package main

import "github.com/chenhg5/linker/internal/daemon"

// updateInstaller: no app release for this system; Linker says where to
// download one.
func updateInstaller() func(string) error { return nil }

// sharedInstall: only Windows installs Linker for everyone on a computer.
func sharedInstall() daemon.SharedInstall { return nil }
