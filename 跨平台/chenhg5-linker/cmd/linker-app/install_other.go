//go:build !windows

package main

import "github.com/chenhg5/linker/internal/elevation"

// ensureInstalled: the fixed install location, Start menu shortcut and
// uninstall entry are Windows' (#294).
func ensureInstalled(exe, home string, preview bool) (string, bool, error) { return "", false, nil }

// noticeOlderCopy is only used on Windows.
func noticeOlderCopy(home, exe string) {}

// startInstalled is only used on Windows.
func startInstalled(exe string) error { return nil }

// dispatchFinishUpdate is only used on Windows.
func dispatchFinishUpdate(args []string) (bool, error) { return false, nil }

// dispatchUninstall is only used on Windows.
func dispatchUninstall(args []string) (bool, error) { return false, nil }

// dispatchInstallAllUsers is only used on Windows.
func dispatchInstallAllUsers(args []string) (bool, int) { return false, 0 }

// dispatchMachineUninstall is only used on Windows.
func dispatchMachineUninstall(args []string) (bool, int) { return false, 0 }

// installScope: only Windows has installs to tell apart.
func installScope() string { return "" }

// InstallForAllUsers is only available on Windows.
func InstallForAllUsers() error { return elevation.ErrUnsupported }

// dispatchUpdateStep is only used on Windows.
func dispatchUpdateStep(args []string) (bool, int) { return false, 0 }
