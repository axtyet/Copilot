package main

import (
	"testing"

	"github.com/wailsapp/wails/v3/pkg/application"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/traymenu"
)

// Wails only logs a shortcut it cannot read and leaves the item without one.
func TestTrayShortcutsAreReadByWails(t *testing.T) {
	seen := map[string]bool{}
	for _, it := range traymenu.Build(traymenu.Input{Status: api.Status{Running: true, Mode: "rule", Listen: "127.0.0.1:7890"}, GOOS: "darwin", Name: "Linker"}).Items {
		if it.Shortcut == "" {
			continue
		}
		got := application.NewMenuItem(it.Label).SetAccelerator(it.Shortcut).GetAccelerator()
		if got == "" || seen[got] {
			t.Errorf("%s: shortcut %q reads as %q (seen %v)", it.Label, it.Shortcut, got, seen)
		}
		seen[got] = true
	}
	if len(seen) != 8 {
		t.Errorf("%d shortcuts, want 8: %v", len(seen), seen)
	}
}
