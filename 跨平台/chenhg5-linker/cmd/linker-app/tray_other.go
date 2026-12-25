//go:build !linux

package main

// trayShown: macOS's menu bar and Windows' notification area always show it.
func trayShown() bool { return true }
