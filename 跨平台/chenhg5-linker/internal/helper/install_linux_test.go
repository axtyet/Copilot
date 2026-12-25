package helper

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func fakeSystemd(t *testing.T, running bool) *[]string {
	t.Helper()
	var calls []string
	oldCtl, oldRun := systemctl, systemdRunning
	systemctl = func(args ...string) error { calls = append(calls, strings.Join(args, " ")); return nil }
	systemdRunning = func() bool { return running }
	t.Cleanup(func() { systemctl, systemdRunning = oldCtl, oldRun })
	return &calls
}

func tempPaths(t *testing.T) (Paths, string) {
	root := t.TempDir()
	src := filepath.Join(root, "src-linker")
	if err := os.WriteFile(src, []byte("#!/bin/sh\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	return Paths{
		Socket: filepath.Join(root, "run", "h.sock"),
		Dir:    filepath.Join(root, "var", "lib", "dev.linker.helper"),
		Binary: filepath.Join(root, "usr", "local", "lib", "dev.linker.helper", "linker"),
		Unit:   filepath.Join(root, "etc", "systemd", "system", "dev.linker.helper.service"),
	}, src
}

func TestInstallSystemdService(t *testing.T) {
	if os.Geteuid() != 0 {
		t.Skip("copies a root-owned binary: needs root")
	}
	calls := fakeSystemd(t, true)
	p, src := tempPaths(t)
	if err := install(p, Label, 1000, src); err != nil {
		t.Fatal(err)
	}
	unit, err := os.ReadFile(p.Unit)
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		"ExecStart=" + p.Binary + " helper run --label dev.linker.helper --owner-uid 1000",
		"Restart=always", "ProtectHome=read-only", "WantedBy=multi-user.target",
	} {
		if !strings.Contains(string(unit), want) {
			t.Errorf("unit lacks %q:\n%s", want, unit)
		}
	}
	if fi, err := os.Stat(p.Binary); err != nil || fi.Mode().Perm() != 0o755 {
		t.Fatalf("binary: %v %v", fi, err)
	}
	if got := strings.Join(*calls, "; "); got != "daemon-reload; enable dev.linker.helper.service; restart dev.linker.helper.service" {
		t.Fatalf("first install: %s", got)
	}
	// An upgrade with the same unit: no reload, just a restart on the new binary.
	*calls = nil
	if err := install(p, Label, 1000, src); err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(*calls, "; "); got != "enable dev.linker.helper.service; restart dev.linker.helper.service" {
		t.Fatalf("upgrade: %s", got)
	}
	*calls = nil
	if err := uninstall(p, Label); err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(*calls, "; "); got != "disable --now dev.linker.helper.service; daemon-reload" {
		t.Fatalf("uninstall: %s", got)
	}
	for _, f := range []string{p.Unit, p.Binary, p.Dir, filepath.Dir(p.Binary)} {
		if _, err := os.Stat(f); !os.IsNotExist(err) {
			t.Errorf("%s still there", f)
		}
	}
}

func TestInstallWithoutSystemd(t *testing.T) {
	fakeSystemd(t, false)
	p, src := tempPaths(t)
	if err := install(p, Label, 1000, src); err == nil || !strings.Contains(err.Error(), "sudo linker helper run") {
		t.Fatalf("got %v", err)
	}
	if CanInstallService() {
		t.Fatal("CanInstallService without systemd")
	}
}

func TestInstallWithPolkit(t *testing.T) {
	old := pkexec
	t.Cleanup(func() { pkexec = old })
	var got []string
	exit := func(code string) ([]byte, error) {
		return exec.Command("sh", "-c", "echo nope >&2; exit "+code).CombinedOutput()
	}
	pkexec = func(args ...string) ([]byte, error) { got = args; return nil, nil }
	if err := InstallWithPolkit("/usr/lib/linker/linker", PreviewLabel); err != nil {
		t.Fatal(err)
	}
	if strings.Join(got[:5], " ") != "/usr/lib/linker/linker helper install --label "+PreviewLabel || got[5] != "--owner-uid" {
		t.Fatalf("args %v", got)
	}
	for code, want := range map[string]string{"126": "cancelled", "127": "sudo linker helper install", "1": "nope"} {
		pkexec = func(...string) ([]byte, error) { return exit(code) }
		if err := InstallWithPolkit("/usr/lib/linker/linker", Label); err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("exit %s: %v, want %q", code, err, want)
		}
	}
}

func TestSystemdQuote(t *testing.T) {
	if systemdQuote("/usr/local/lib/x/linker") != "/usr/local/lib/x/linker" || systemdQuote(`/opt/a b`) != `"/opt/a b"` {
		t.Fatal("quote")
	}
}
