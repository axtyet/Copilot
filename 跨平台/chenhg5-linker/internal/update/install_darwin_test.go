package update

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// TestInstallMac installs a real release DMG over a stand-in bundle. It
// needs a notarized DMG: LINKER_TEST_DMG=/path/Linker_vX_macos.dmg.
func TestInstallMac(t *testing.T) {
	src := os.Getenv("LINKER_TEST_DMG")
	if src == "" {
		t.Skip("set LINKER_TEST_DMG to a release DMG")
	}
	dir := t.TempDir()
	dmg := filepath.Join(dir, "updates", filepath.Base(src))
	os.MkdirAll(filepath.Dir(dmg), 0o700)
	if out, err := exec.Command("cp", src, dmg).CombinedOutput(); err != nil {
		t.Fatalf("%v %s", err, out)
	}
	bundle := filepath.Join(dir, "Applications", "Linker.app")
	os.MkdirAll(filepath.Join(bundle, "Contents"), 0o755)
	os.WriteFile(filepath.Join(bundle, "Contents", "old"), []byte("old"), 0o644)

	if err := InstallMac(dmg, bundle, os.Getpid(), "dev.linker.preview.not", false); err == nil {
		t.Fatal("a DMG with another bundle ID was accepted")
	}
	app := exec.Command("sleep", "2") // stands in for the running app
	if err := app.Start(); err != nil {
		t.Fatal(err)
	}
	if err := InstallMac(dmg, bundle, app.Process.Pid, "dev.linker.app", false); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(bundle, "Contents", "old")); err != nil {
		t.Fatal("bundle replaced before the app quit")
	}
	app.Wait()
	done := filepath.Join(filepath.Dir(dmg), "Linker.app.done")
	for i := 0; i < 100; i++ {
		if b, _ := os.ReadFile(done); len(b) > 0 {
			break
		}
		time.Sleep(200 * time.Millisecond)
	}
	if b, _ := os.ReadFile(done); strings.TrimSpace(string(b)) != "installed" {
		t.Fatalf("install script: %q", b)
	}
	if _, err := os.Stat(filepath.Join(bundle, "Contents", "old")); !os.IsNotExist(err) {
		t.Fatal("old bundle content still there")
	}
	out, err := exec.Command(filepath.Join(bundle, "Contents", "Resources", "linker"), "version").Output()
	if err != nil || !strings.Contains(string(out), "v0.") {
		t.Fatalf("installed app's CLI: %v %s", err, out)
	}
	if _, err := os.Stat(bundle + ".old"); !os.IsNotExist(err) {
		t.Fatal("backup left behind")
	}
	if out, err := exec.Command("/usr/bin/codesign", "--verify", "--deep", "--strict", bundle).CombinedOutput(); err != nil {
		t.Fatalf("installed bundle's signature: %s", out)
	}
}
