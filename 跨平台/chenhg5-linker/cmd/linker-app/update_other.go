//go:build !darwin && !windows && !linux

package main

// updateInstaller: no app release for this system; Linker says where to
// download one.
func updateInstaller() func(string) error { return nil }
