//go:build !windows

package main

import "os"

// exitApp ends the process (see exit_windows.go).
func exitApp(code int) { os.Exit(code) }
