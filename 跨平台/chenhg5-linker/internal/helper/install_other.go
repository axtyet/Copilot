//go:build !darwin && !linux && !windows

package helper

import "errors"

// Install registers the helper as a system service (macOS only for now; on
// Linux run `sudo linker helper run --owner-uid <uid>` from a service file).
func Install(string, int) error {
	return errors.New("installing the Linker Helper as a service is supported on macOS; on Linux run `sudo linker helper run`")
}

// Uninstall removes the helper service.
func Uninstall(string) error { return errors.New("the Linker Helper service is macOS only for now") }

// Installed reports whether the helper's service is registered.
func Installed(string) bool { return false }
