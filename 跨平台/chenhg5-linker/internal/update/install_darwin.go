package update

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
)

// InstallMac replaces the app bundle at bundle with the Linker.app in dmg
// (a release DMG whose checksum was verified). It mounts the DMG, checks
// the app inside is signed, accepted by Gatekeeper (notarized) and has
// bundleID, copies it next to the DMG, and starts a detached script that
// waits for process pid to exit, swaps the bundle (the old one comes back
// if the copy fails), keeps the old one as the previous copy when the disk
// has room (PreviousDir) and, with relaunch, opens the new one. The caller
// then quits.
func InstallMac(dmg, bundle string, pid int, bundleID string, relaunch bool) error {
	if !strings.HasSuffix(bundle, ".app") {
		return errors.New("not an app bundle: " + bundle)
	}
	mnt, err := os.MkdirTemp("", "linker-update-")
	if err != nil {
		return err
	}
	if out, err := exec.Command("/usr/bin/hdiutil", "attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mnt, dmg).CombinedOutput(); err != nil {
		return fmt.Errorf("mount: %v: %s", err, strings.TrimSpace(string(out)))
	}
	defer exec.Command("/usr/bin/hdiutil", "detach", "-quiet", mnt).Run()
	src := filepath.Join(mnt, "Linker.app")
	if err := checkMacApp(src, bundleID); err != nil {
		return err
	}
	staged := filepath.Join(filepath.Dir(dmg), "Linker.app")
	os.RemoveAll(staged)
	if out, err := exec.Command("/usr/bin/ditto", src, staged).CombinedOutput(); err != nil {
		return fmt.Errorf("copy: %v: %s", err, strings.TrimSpace(string(out)))
	}
	return startMacSwap(staged, bundle, pid, relaunch)
}

// InstallMacApp replaces the app bundle at bundle with app, a Linker.app
// in the updates folder: the previous copy taken out for going back
// (TakePrevious). It runs the same checks as InstallMac (signature,
// Gatekeeper, bundle ID) and the same swap, so the app it replaces is
// kept in turn and going back can itself be undone.
func InstallMacApp(app, bundle string, pid int, bundleID string, relaunch bool) error {
	if !strings.HasSuffix(bundle, ".app") {
		return errors.New("not an app bundle: " + bundle)
	}
	if filepath.Base(app) != "Linker.app" {
		return errors.New("not Linker.app: " + app)
	}
	if err := checkMacApp(app, bundleID); err != nil {
		return err
	}
	return startMacSwap(app, bundle, pid, relaunch)
}

// checkMacApp checks the app at src is signed, accepted by Gatekeeper
// (notarized) and has bundleID.
func checkMacApp(src, bundleID string) error {
	if out, err := exec.Command("/usr/bin/codesign", "--verify", "--deep", "--strict", src).CombinedOutput(); err != nil {
		return fmt.Errorf("the new app's signature does not verify: %s", strings.TrimSpace(string(out)))
	}
	if out, err := exec.Command("/usr/sbin/spctl", "--assess", "--type", "execute", src).CombinedOutput(); err != nil {
		return fmt.Errorf("macOS does not accept the new app (not notarized?): %s", strings.TrimSpace(string(out)))
	}
	id, _ := exec.Command("/usr/bin/defaults", "read", filepath.Join(src, "Contents", "Info"), "CFBundleIdentifier").Output()
	if got := strings.TrimSpace(string(id)); got != bundleID {
		return fmt.Errorf("the app is %q, not %q", got, bundleID)
	}
	return nil
}

// startMacSwap starts the detached script that swaps staged (a Linker.app
// in the updates folder) in for bundle once process pid has exited.
func startMacSwap(staged, bundle string, pid int, relaunch bool) error {
	dir := filepath.Dir(staged)
	previous := PreviousDir(dir)
	keep := RoomToKeep(previous, PathSize(bundle))
	script := filepath.Join(dir, "install.sh")
	body := macInstallScript(bundle, staged, previous, keep, pid, relaunch)
	os.Remove(staged + ".done")
	if err := os.WriteFile(script, []byte(body), 0o700); err != nil {
		return err
	}
	cmd := exec.Command("/bin/sh", script)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true} // outlives the app
	return cmd.Start()
}
