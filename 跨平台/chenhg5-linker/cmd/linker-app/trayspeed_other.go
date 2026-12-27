//go:build !darwin || !cgo

package main

import "github.com/chenhg5/linker/internal/traymenu"

// drawTrayBar: only the macOS menu bar has more than the icon and its title
// (see trayspeed_darwin.go).
func drawTrayBar(traymenu.Bar) bool { return true }
