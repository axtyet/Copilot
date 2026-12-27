package helper

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/chenhg5/linker/internal/killswitch"
)

// On Linux the helper is a systemd system service: the binary is copied to
// /usr/local/lib/<label>/linker (root-owned) and
// /etc/systemd/system/<label>.service starts it at boot and restarts it if
// it exits.

// systemctl runs systemctl; tests replace it.
var systemctl = func(args ...string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "systemctl", args...).CombinedOutput()
	if err != nil {
		return fmt.Errorf("systemctl %s: %v: %s", strings.Join(args, " "), err, strings.TrimSpace(string(out)))
	}
	return nil
}

// systemdRunning reports whether systemd manages this system; tests replace it.
var systemdRunning = func() bool {
	fi, err := os.Stat("/run/systemd/system")
	return err == nil && fi.IsDir()
}

var errNoSystemd = errors.New("this system does not run systemd, so the Linker Helper cannot be installed as a service; run `sudo linker helper run` and keep it running instead")

// unitFile is the systemd service for the helper.
func unitFile(label, binary, dir string, ownerUID int) string {
	return fmt.Sprintf(`[Unit]
Description=Linker Helper (%[1]s): enhanced mode for Linker
After=network.target

[Service]
ExecStart=%[2]s helper run --label %[1]s --owner-uid %[3]d
Restart=always
RestartSec=2
Environment=HOME=%[4]s
StateDirectory=%[1]s
# The helper needs root for the virtual network interface and routes. It
# writes only its own folder and its socket; the owner's home is read-only.
NoNewPrivileges=yes
ProtectSystem=full
ProtectHome=read-only
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
`, label, systemdQuote(binary), ownerUID, dir)
}

// systemdQuote quotes a path for ExecStart when it needs it.
func systemdQuote(s string) string {
	if !strings.ContainsAny(s, " \t\"'\\") {
		return s
	}
	return `"` + strings.NewReplacer(`\`, `\\`, `"`, `\"`).Replace(s) + `"`
}

// Install copies the running linker binary to a root-owned place and
// registers it as a systemd service that starts at boot. It needs root (the
// app asks through polkit). Installing again replaces the binary (an
// upgrade) and restarts the service.
func Install(label string, ownerUID int) error {
	if os.Geteuid() != 0 {
		return errors.New("installing the Linker Helper needs administrator rights")
	}
	src, err := os.Executable()
	if err != nil {
		return err
	}
	return install(PathsFor(label), label, ownerUID, src)
}

func install(p Paths, label string, ownerUID int, src string) error {
	if ownerUID <= 0 {
		return errors.New("owner uid is required")
	}
	if !systemdRunning() {
		return errNoSystemd
	}
	for _, d := range []string{filepath.Dir(p.Binary), p.Dir} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			return err
		}
	}
	if err := copyRootOwned(src, p.Binary); err != nil {
		return err
	}
	unit := unitFile(label, p.Binary, p.Dir, ownerUID)
	old, _ := os.ReadFile(p.Unit)
	if err := os.MkdirAll(filepath.Dir(p.Unit), 0o755); err != nil {
		return err
	}
	if err := os.WriteFile(p.Unit, []byte(unit), 0o644); err != nil {
		return err
	}
	if string(old) != unit {
		if err := systemctl("daemon-reload"); err != nil {
			return err
		}
	}
	if err := systemctl("enable", label+".service"); err != nil {
		return err
	}
	// restart starts a stopped service too, and picks up the new binary.
	return systemctl("restart", label+".service")
}

// Uninstall stops the helper and removes its files.
func Uninstall(label string) error {
	if os.Geteuid() != 0 {
		return errors.New("removing the Linker Helper needs administrator rights")
	}
	return uninstall(PathsFor(label), label)
}

func uninstall(p Paths, label string) error {
	if systemdRunning() {
		_ = systemctl("disable", "--now", label+".service")
	}
	if err := os.Remove(p.Unit); err != nil && !os.IsNotExist(err) {
		return err
	}
	if systemdRunning() {
		_ = systemctl("daemon-reload")
	}
	// Without the Helper nothing could lift a kill switch's block.
	if err := killswitch.Lift(p.Dir); err != nil {
		return fmt.Errorf("lifting the kill switch: %v", err)
	}
	for _, f := range []string{p.Binary, p.Socket} {
		if err := os.Remove(f); err != nil && !os.IsNotExist(err) {
			return err
		}
	}
	_ = os.Remove(filepath.Dir(p.Binary))
	return os.RemoveAll(p.Dir)
}

// Installed reports whether the helper's service is registered.
func Installed(label string) bool {
	_, err := os.Stat(PathsFor(label).Unit)
	return err == nil
}

// pkexec runs a command as root through polkit, which shows the desktop's
// own password prompt; tests replace it.
var pkexec = func(args ...string) ([]byte, error) {
	return exec.Command("pkexec", args...).CombinedOutput()
}

// ServiceManager reports whether the helper can be installed as a system
// service here at all (with sudo, if not through polkit).
func ServiceManager() bool { return systemdRunning() }

// CanInstallService reports whether Linker can install the helper as a
// service itself: systemd runs the system, and polkit's pkexec is there to
// ask for the password in a desktop session.
func CanInstallService() bool {
	if !systemdRunning() {
		return false
	}
	if _, err := exec.LookPath("pkexec"); err != nil {
		return false
	}
	return os.Getenv("DISPLAY") != "" || os.Getenv("WAYLAND_DISPLAY") != ""
}

// InstallWithPolkit installs or upgrades the helper by running
// `cli helper install` as root through pkexec. Linker never sees the
// password.
func InstallWithPolkit(cli, label string) error {
	out, err := pkexec(cli, "helper", "install", "--label", label, "--owner-uid", strconv.Itoa(os.Getuid()))
	if err == nil {
		return nil
	}
	var ee *exec.ExitError
	if errors.As(err, &ee) {
		switch ee.ExitCode() {
		case 126: // the person dismissed the dialog, or is not allowed
			return errors.New("cancelled: the helper was not installed")
		case 127: // no polkit agent, or authorization failed
			return fmt.Errorf("could not ask for the administrator password (no polkit agent?); run `sudo %s helper install` in a terminal", filepath.Base(cli))
		}
	}
	msg := strings.TrimSpace(string(out))
	if msg == "" {
		msg = err.Error()
	}
	return fmt.Errorf("installing the helper: %s", msg)
}
