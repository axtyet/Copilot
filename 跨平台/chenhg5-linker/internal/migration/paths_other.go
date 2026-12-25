//go:build !darwin && !windows

package migration

import (
	"io/fs"
	"runtime"
)

func platformClashXFiles(home string) []string { return nil }

func platformLocations(home, data string) []location { return knownLocations(runtime.GOOS, home, data) }
func cloudPlaceholder(info fs.FileInfo) bool         { return false }
