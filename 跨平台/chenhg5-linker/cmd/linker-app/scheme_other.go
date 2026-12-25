//go:build !windows

package main

// registerLinkScheme: macOS reads linker:// from Info.plist and Linux from
// the .desktop file the package installs.
func registerLinkScheme() {}
