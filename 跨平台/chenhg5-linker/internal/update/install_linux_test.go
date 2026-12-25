package update

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestInstallAppImage(t *testing.T) {
	dir := t.TempDir()
	img := filepath.Join(dir, "Linker.AppImage")
	marker := filepath.Join(dir, "started")
	// The "old" image; the new one records that it was started.
	if err := os.WriteFile(img, []byte("#!/bin/sh\necho old\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	newImg := filepath.Join(dir, "download.AppImage")
	if err := os.WriteFile(newImg, []byte("#!/bin/sh\necho new > "+marker+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	// A stand-in for the running app: the relaunch waits for it to exit.
	app := exec.Command("sleep", "1")
	if err := app.Start(); err != nil {
		t.Fatal(err)
	}
	if err := InstallAppImage(newImg, img, app.Process.Pid, true); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(img)
	if !strings.Contains(string(b), "echo new") {
		t.Fatalf("image not replaced: %s", b)
	}
	if fi, _ := os.Stat(img); fi.Mode().Perm()&0o100 == 0 {
		t.Fatal("not executable")
	}
	if _, err := os.Stat(marker); err == nil {
		t.Fatal("relaunched before the app quit")
	}
	_ = app.Wait()
	for i := 0; i < 50; i++ {
		if _, err := os.Stat(marker); err == nil {
			return
		}
		time.Sleep(100 * time.Millisecond)
	}
	t.Fatal("new image not started after the app quit")
}

func TestInstallAppImageNotAnAppImage(t *testing.T) {
	if err := InstallAppImage("x", "", 1, false); err == nil {
		t.Fatal("expected error")
	}
}
