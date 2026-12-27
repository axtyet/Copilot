package wininstall

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestParseUpdateArgs(t *testing.T) {
	file := `C:\Users\a\AppData\Local\linker\updates\Linker_v0.9.0_windows_amd64.exe`
	a, err := ParseUpdateArgs(ApplyUpdateArgs(file, "v0.9.0", "127.0.0.1:7890"))
	if err != nil || a.Step != StepApply || a.File != file || a.Version != "v0.9.0" || a.Proxy != "127.0.0.1:7890" {
		t.Fatalf("apply: %+v, %v", a, err)
	}
	if a, err := ParseUpdateArgs(ApplyUpdateArgs(file, "v0.9.0", "")); err != nil || a.Proxy != "" {
		t.Errorf("without a proxy: %+v, %v", a, err)
	}
	// A path that is not a local file is the step's to refuse, with
	// ExitChecksum (TestApplyUpdateTakesLocalFilesOnly), not a usage error.
	for _, path := range []string{
		"relative.exe",
		`\\server\share\Linker_v0.9.0_windows_amd64.exe`,
		`\\?\C:\Linker_v0.9.0_windows_amd64.exe`,
		"/tmp/Linker_v0.9.0_windows_amd64.exe",
	} {
		if a, err := ParseUpdateArgs(ApplyUpdateArgs(path, "v0.9.0", "")); err != nil || a.File != path {
			t.Errorf("%s: %+v, %v", path, a, err)
		}
	}
	for _, bad := range [][]string{
		ApplyUpdateArgs("", "v0.9.0", ""),
		ApplyUpdateArgs(file, "v0.9.0", "0.0.0.0:7890"),
		ApplyUpdateArgs(file, "0.9", ""),
		ApplyUpdateArgs(file, "v0.9.0", "example.com:80"),
		ApplyUpdateArgs(file, "v0.9.0", "127.0.0.1"),
		{applyUpdateArg},
	} {
		if _, err := ParseUpdateArgs(bad); err == nil {
			t.Errorf("%v: no error", bad)
		}
	}
	if a, _ := ParseUpdateArgs(RollbackArgs()); a.Step != StepRollback {
		t.Errorf("rollback: %+v", a)
	}
	if a, _ := ParseUpdateArgs(ForgetPreviousArgs()); a.Step != StepForgetPrev {
		t.Errorf("forget: %+v", a)
	}
	if a, err := ParseUpdateArgs([]string{"--hidden"}); err != nil || a.Step != NoUpdateStep {
		t.Errorf("other args: %+v, %v", a, err)
	}
}

func TestLoopbackAddr(t *testing.T) {
	for addr, want := range map[string]bool{
		"127.0.0.1:7890": true, "[::1]:7890": true, "localhost:1": true, "0.0.0.0:7890": false,
		"192.168.1.2:7890": false, "example.com:7890": false, "127.0.0.1:0": false, "127.0.0.1:x": false, "127.0.0.1": false,
	} {
		if got := loopbackAddr(addr); got != want {
			t.Errorf("loopbackAddr(%q) = %v", addr, got)
		}
	}
}

func TestLocalDrivePath(t *testing.T) {
	for p, want := range map[string]bool{
		`C:\Users\a\x.exe`: true, `d:/x/y.exe`: true,
		`\\server\share\x.exe`: false, `\\?\C:\x.exe`: false, `\\.\C:\x.exe`: false, `//server/share/x.exe`: false,
		`C:x.exe`: false, `x.exe`: false, `/tmp/x.exe`: false, `C:\a\..\x.exe`: false, `C:\a\x.exe:stream`: false, `1:\x.exe`: false,
	} {
		if got := localDrivePath(p); got != want {
			t.Errorf("localDrivePath(%q) = %v", p, got)
		}
	}
}

func TestLoopbackProxy(t *testing.T) {
	for listen, want := range map[string]string{
		"127.0.0.1:7890": "127.0.0.1:7890", "0.0.0.0:7890": "127.0.0.1:7890", "[::]:7890": "127.0.0.1:7890", ":7890": "127.0.0.1:7890",
		"192.168.1.2:7890": "", "": "",
	} {
		if got := LoopbackProxy(listen); got != want {
			t.Errorf("LoopbackProxy(%q) = %q, want %q", listen, got, want)
		}
	}
}

func TestUpdateFileVersion(t *testing.T) {
	for name, want := range map[string]string{
		filepath.Join("C", "Users", "a", "updates", "Linker_v0.9.1_windows_amd64.exe"): "v0.9.1",
		"Linker_v0.9.1_windows_arm64.exe":                                              "v0.9.1",
		"Linker.exe":                                                                   "",
		"Linker_v0.9_windows_amd64.exe":                                                "",
	} {
		if got := UpdateFileVersion(name); got != want {
			t.Errorf("UpdateFileVersion(%q) = %q, want %q", name, got, want)
		}
	}
}

// TestReadPrevious: the note counts only with its kept program beside it.
func TestReadPrevious(t *testing.T) {
	m := testMachine(t.TempDir())
	if _, err := m.ReadPrevious(); err == nil {
		t.Fatal("nothing kept, but a previous version")
	}
	if err := os.MkdirAll(m.PreviousDir(), 0o755); err != nil {
		t.Fatal(err)
	}
	want := MachinePrevious{Version: "0.8.0", To: "v0.9.0", At: time.Now().UTC().Truncate(time.Second), SHA256: "ab"}
	if err := m.writePrevious(want); err != nil {
		t.Fatal(err)
	}
	if _, err := m.ReadPrevious(); err == nil {
		t.Error("a note without its program counts")
	}
	if err := os.WriteFile(filepath.Join(m.PreviousDir(), ExeName), []byte("Linker 0.8.0"), 0o644); err != nil {
		t.Fatal(err)
	}
	if got, err := m.ReadPrevious(); err != nil || got != want {
		t.Errorf("ReadPrevious = %+v, %v", got, err)
	}
	if err := m.forgetPrevious(); err != nil {
		t.Fatal(err)
	}
	if _, err := m.ReadPrevious(); err == nil {
		t.Error("forgotten, but still there")
	}
}
