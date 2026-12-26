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

// TestInstallAppImageKeepsThePrevious: the replaced image is kept beside
// the downloads, and not when the disk is short.
func TestInstallAppImageKeepsThePrevious(t *testing.T) {
	for _, room := range []bool{true, false} {
		dir := t.TempDir()
		img := filepath.Join(dir, "Linker.AppImage")
		os.WriteFile(img, []byte("old"), 0o755)
		updates := filepath.Join(dir, "home", "updates")
		os.MkdirAll(PreviousDir(updates), 0o700)
		os.WriteFile(filepath.Join(PreviousDir(updates), "Linker.AppImage"), []byte("older"), 0o700)
		newImg := filepath.Join(updates, "Linker_v2_linux_amd64.AppImage")
		os.WriteFile(newImg, []byte("new"), 0o644)
		if !room {
			withFree(t, 1, nil)
		}
		if err := InstallAppImage(newImg, img, 1, false); err != nil {
			t.Fatal(err)
		}
		if b, _ := os.ReadFile(img); string(b) != "new" {
			t.Fatalf("image: %q", b)
		}
		b, err := os.ReadFile(filepath.Join(PreviousDir(updates), "Linker.AppImage"))
		if room && string(b) != "old" {
			t.Errorf("kept %q (%v)", b, err)
		}
		if !room && !os.IsNotExist(err) {
			t.Errorf("kept %q with no room", b)
		}
		if _, err := os.Stat(PreviousDir(updates) + ".hold"); !os.IsNotExist(err) {
			t.Error("the holding folder is left")
		}
	}
}
