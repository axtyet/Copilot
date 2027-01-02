//go:build !darwin && !linux

package helper

// openFiles: Windows has no per-process limit on open files to run into.
func openFiles() (open, limit int) { return 0, 0 }
