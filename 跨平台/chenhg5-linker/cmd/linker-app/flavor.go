package main

import (
	"os"
	"path/filepath"

	"github.com/chenhg5/linker/internal/autostart"
	"github.com/chenhg5/linker/internal/daemon"
)

// flavor is "" for the official app and "preview" for test builds
// (make preview-app sets it with -ldflags "-X main.flavor=preview").
// A preview keeps its own data, port, CLI link and login item, so testing
// it never touches the official Linker.
var flavor string

func isPreview() bool { return flavor == "preview" }

func appName() string {
	if isPreview() {
		return "Linker Preview"
	}
	return "Linker"
}

// appHome is the data directory (LINKER_HOME still wins, for tests).
func appHome() (string, error) {
	if h := os.Getenv("LINKER_HOME"); h != "" || !isPreview() {
		return daemon.DefaultHome()
	}
	dir, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, "linker-preview"), nil
}

// apiAddr is the loopback address for the CLI and agents.
func apiAddr() string {
	if a := os.Getenv("LINKER_API_ADDR"); a != "" {
		return a
	}
	return defaultAPIAddr()
}

// defaultAPIAddr is the flavour's usual API address. When it is taken by
// another program, the daemon moves to a free port (daemon.RunOptions
// FallbackPort); an address set in LINKER_API_ADDR is used as given.
func defaultAPIAddr() string {
	if isPreview() {
		return "127.0.0.1:9098"
	}
	return "127.0.0.1:9097"
}

// cliLinkName is the command linked into ~/.local/bin.
func cliLinkName() string {
	if isPreview() {
		return "linker-preview"
	}
	return "linker"
}

func init() {
	if isPreview() {
		autostart.Label = "dev.linker.app.preview"
	}
}
