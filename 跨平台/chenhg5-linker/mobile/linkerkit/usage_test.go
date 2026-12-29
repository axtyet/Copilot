package linkerkit

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/chenhg5/linker/internal/daemon"
)

// On iPhone the data usage, which holds sites, is in linker/usage of the
// shared directory: the folder keepUsageOutOfBackups in
// ios/Shared/SharedDirectory.swift leaves out of backups. Change both.
func TestUsageFolderTheAppLeavesOutOfBackups(t *testing.T) {
	dir := t.TempDir()
	old := filepath.Join(dir, HomeDir, "stats.json")
	if err := os.MkdirAll(filepath.Dir(old), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(old, []byte(`{"version":2,"days":{}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	m, err := newManager(dir, nil, daemon.PlatformIOS)
	if err != nil {
		t.Fatal(err)
	}
	defer m.Close()
	if _, err := os.Stat(filepath.Join(dir, "linker", "usage", "stats.json")); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(old); !os.IsNotExist(err) {
		t.Fatalf("the old file stays: %v", err)
	}
}
