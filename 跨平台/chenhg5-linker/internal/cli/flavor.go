package cli

import (
	"os"
	"path/filepath"
	"runtime"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/daemon"
	"github.com/chenhg5/linker/internal/helper"
)

// Flavor is set at build time for the CLI shipped in Linker Preview.
// A different command name alone must not leave it targeting the real app.
var Flavor string

func defaultHome() (string, error) {
	if Flavor != "preview" || os.Getenv("LINKER_HOME") != "" {
		return daemon.DefaultHome()
	}
	dir, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, "linker-preview"), nil
}

// helperSetup is how a person starts the Linker Helper for label on this
// system: a service on macOS and on Linux with systemd, a foreground
// process on other Linux systems.
func helperSetup(label string) api.HelperSetup {
	mode := ""
	switch {
	case runtime.GOOS == "darwin", runtime.GOOS == "linux" && helper.ServiceManager():
		mode = api.HelperSetupInstall
	case runtime.GOOS == "linux":
		mode = api.HelperSetupRun
	default:
		return api.HelperSetup{}
	}
	name := "linker"
	if Flavor == "preview" {
		name = "linker-preview"
	}
	cmd := "sudo " + name + " helper " + mode
	if label != defaultHelperLabel() {
		cmd += " --label " + label
	}
	return api.HelperSetup{Command: cmd, Mode: mode}
}

func defaultHelperLabel() string {
	if Flavor == "preview" {
		return helper.PreviewLabel
	}
	return helper.Label
}

func defaultAPIAddr() string {
	if Flavor == "preview" {
		return "127.0.0.1:9098"
	}
	return "127.0.0.1:9097"
}

// helperInstaller installs the Linker Helper for label with this binary
// where Linker can ask for the password itself (polkit on a Linux desktop),
// or is nil: the daemon then tells people the command to run (helperSetup).
func helperInstaller(label string) func() error {
	if !helper.CanInstallService() {
		return nil
	}
	return func() error {
		exe, err := os.Executable()
		if err != nil {
			return err
		}
		return helper.InstallWithPolkit(exe, label)
	}
}
