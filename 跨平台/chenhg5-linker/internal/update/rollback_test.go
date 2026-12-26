package update

import (
	"os"
	"path/filepath"
	"testing"
)

func TestTakePrevious(t *testing.T) {
	for _, c := range []struct{ name, want string }{
		{"Linker.exe", "rollback-Linker.exe"},
		{"Linker-x86_64.AppImage", "rollback-Linker-x86_64.AppImage"},
		{MacPreviousName, "Linker.app"},
	} {
		t.Run(c.name, func(t *testing.T) {
			updates := t.TempDir()
			dir := PreviousDir(updates)
			os.MkdirAll(dir, 0o700)
			if c.name == MacPreviousName {
				os.MkdirAll(filepath.Join(dir, c.name, "Contents"), 0o700)
				os.WriteFile(filepath.Join(dir, c.name, "Contents", "version"), []byte("v1"), 0o600)
			} else {
				os.WriteFile(filepath.Join(dir, c.name), []byte("v1"), 0o700)
			}
			taken, err := TakePrevious(updates, c.name)
			if err != nil || taken != filepath.Join(updates, c.want) {
				t.Fatalf("TakePrevious = %q, %v; want %s", taken, err, c.want)
			}
			// Out of the previous folder: the installer keeps the version
			// it replaces there.
			if entries, _ := os.ReadDir(dir); len(entries) != 0 {
				t.Errorf("left in the previous folder: %v", entries)
			}
			if err := PutBack(updates, taken, c.name); err != nil {
				t.Fatal(err)
			}
			if _, err := os.Stat(filepath.Join(dir, c.name)); err != nil {
				t.Errorf("not put back: %v", err)
			}
		})
	}
	if _, err := TakePrevious(t.TempDir(), "Linker.exe"); err == nil {
		t.Error("took a copy that is not there")
	}
	if _, err := TakePrevious(t.TempDir(), "../Linker.exe"); err == nil {
		t.Error("took a path outside the previous folder")
	}
}

func TestFileSum(t *testing.T) {
	dir := t.TempDir()
	f := filepath.Join(dir, "f")
	os.WriteFile(f, []byte("abc"), 0o600)
	if sum, err := FileSum(f); err != nil || sum != "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" {
		t.Errorf("FileSum = %q, %v", sum, err)
	}
	if sum, err := FileSum(dir); err != nil || sum != "" {
		t.Errorf("a folder: %q, %v", sum, err)
	}
	if _, err := FileSum(filepath.Join(dir, "none")); err == nil {
		t.Error("no error for a missing file")
	}
}
