package update

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
)

// InstallMac replaces the app bundle at bundle with the Linker.app in dmg
// (a release DMG whose checksum was verified). It mounts the DMG, checks
// the app inside is signed, accepted by Gatekeeper (notarized) and has
// bundleID, copies it next to the DMG, and starts a detached script that
// waits for process pid to exit, swaps the bundle (the old one comes back
// if the copy fails) and, with relaunch, opens it. The caller then quits.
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
	if out, err := exec.Command("/usr/bin/codesign", "--verify", "--deep", "--strict", src).CombinedOutput(); err != nil {
		return fmt.Errorf("the new app's signature does not verify: %s", strings.TrimSpace(string(out)))
	}
	if out, err := exec.Command("/usr/sbin/spctl", "--assess", "--type", "execute", src).CombinedOutput(); err != nil {
		return fmt.Errorf("macOS does not accept the new app (not notarized?): %s", strings.TrimSpace(string(out)))
	}
	id, _ := exec.Command("/usr/bin/defaults", "read", filepath.Join(src, "Contents", "Info"), "CFBundleIdentifier").Output()
	if got := strings.TrimSpace(string(id)); got != bundleID {
		return fmt.Errorf("the DMG holds %q, not %q", got, bundleID)
	}
	staged := filepath.Join(filepath.Dir(dmg), "Linker.app")
	os.RemoveAll(staged)
	if out, err := exec.Command("/usr/bin/ditto", src, staged).CombinedOutput(); err != nil {
		return fmt.Errorf("copy: %v: %s", err, strings.TrimSpace(string(out)))
	}
	open := ""
	if relaunch {
		open = `/usr/bin/open "$B"`
	}
	script := filepath.Join(filepath.Dir(dmg), "install.sh")
	body := `#!/bin/sh
B=` + quote(bundle) + `
S=` + quote(staged) + `
while kill -0 ` + strconv.Itoa(pid) + ` 2>/dev/null; do sleep 0.3; done
rm -rf "$B.old"
mv "$B" "$B.old" || exit 1
if /usr/bin/ditto "$S" "$B"; then rm -rf "$B.old" "$S"; echo installed > "$S.done"; else rm -rf "$B"; mv "$B.old" "$B"; echo failed > "$S.done"; fi
` + open + `
`
	os.Remove(staged + ".done")
	if err := os.WriteFile(script, []byte(body), 0o700); err != nil {
		return err
	}
	cmd := exec.Command("/bin/sh", script)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true} // outlives the app
	return cmd.Start()
}

func quote(s string) string { return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'" }
