//go:build !linux

package helper

import (
	"errors"
	"runtime"
)

// CanInstallService reports whether Linker can install the helper as a
// service by asking for the password through polkit (Linux only).
func CanInstallService() bool { return false }

// ServiceManager reports whether the helper can be installed as a system
// service here at all (with sudo, if not through polkit).
func ServiceManager() bool { return runtime.GOOS == "darwin" }

// InstallWithPolkit is Linux only; the macOS app asks through its own prompt.
func InstallWithPolkit(string, string) error {
	return errors.New("installing through polkit is Linux only")
}
