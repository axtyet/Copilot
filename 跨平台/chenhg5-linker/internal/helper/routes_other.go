//go:build !linux

package helper

// cleanupRoutes: only Linux needs routing rules removed after a crash.
func cleanupRoutes(string) error { return nil }
