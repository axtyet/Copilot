package cli

import (
	bytebuf "bytes"
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/backup"
	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/daemon"
	"github.com/chenhg5/linker/internal/sysproxy"
)

type backupCLICore struct{ core.Core }

func (backupCLICore) Name() string       { return "fixture" }
func (backupCLICore) Running() bool      { return false }
func (backupCLICore) Check([]byte) error { return nil }

type backupCLIProxy struct{}

func (backupCLIProxy) Enable(string, int) error      { return nil }
func (backupCLIProxy) Disable() error                { return nil }
func (backupCLIProxy) Get() (sysproxy.Status, error) { return sysproxy.Status{}, nil }
func TestProfileBackupCLIAndAPI(t *testing.T) {
	home := t.TempDir()
	svc, err := daemon.New(daemon.Config{Home: home, Core: backupCLICore{}, SystemProxy: backupCLIProxy{}})
	if err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewServer(daemon.Handler(svc, "fixture-auth"))
	defer srv.Close()
	ep, _ := json.Marshal(daemon.Endpoint{Addr: strings.TrimPrefix(srv.URL, "http://"), Token: "fixture-auth"})
	if err := os.WriteFile(filepath.Join(home, "daemon.json"), ep, 0600); err != nil {
		t.Fatal(err)
	}
	run := func(args ...string) (int, string) {
		t.Helper()
		var out, errs bytebuf.Buffer
		code := Main(append([]string{"--home", home}, args...), strings.NewReader(""), &out, &errs)
		return code, out.String()
	}
	// Real daemon API and client contract, with a stopped fake core and local home.
	code, _ := run("node", "import", "--text", "socks5://fixture-user:fixture-private@127.0.0.1:12345#fixture-node")
	if code != 0 {
		t.Fatal("node fixture import failed")
	}
	path := filepath.Join(t.TempDir(), "public.json")
	code, out := run("profile", "backup", "--file", path)
	if code != 0 {
		t.Fatal("public export failed")
	}
	if strings.Contains(out, "fixture-private") {
		t.Fatal("CLI printed credentials")
	}
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if bytebuf.Contains(b, []byte("fixture-private")) {
		t.Fatal("public export contains credentials")
	}
	if runtime.GOOS != "windows" {
		st, _ := os.Stat(path)
		if st.Mode().Perm() != 0600 {
			t.Fatal("export permissions")
		}
	}
	d, err := backup.Decode(b)
	if err != nil || d.IncludesSecrets {
		t.Fatal("invalid public file")
	}
	fullPath := filepath.Join(t.TempDir(), "full.json")
	code, out = run("profile", "backup", "--file", fullPath, "--include-secrets")
	if code != 0 || strings.Contains(out, "fixture-private") {
		t.Fatal("full export failed or printed credentials")
	}
	full, _ := os.ReadFile(fullPath)
	if !bytebuf.Contains(full, []byte("fixture-private")) {
		t.Fatal("explicit full export lost credentials")
	}
	dryPath := filepath.Join(t.TempDir(), "dry.json")
	code, _ = run("profile", "backup", "--file", dryPath, "--dry-run")
	if code != ExitDryRun {
		t.Fatal("dry export exit")
	}
	if _, err := os.Stat(dryPath); !os.IsNotExist(err) {
		t.Fatal("dry export wrote a file")
	}
	if code, _ := run("profile", "backup", "--file", "-"); code != ExitUsage {
		t.Fatal("stdout export accepted")
	}
	if code, _ := run("mode", "set", "--mode", "direct"); code != 0 {
		t.Fatal("mode fixture failed")
	}
	code, out = run("profile", "restore", "--file", path)
	if code != 0 {
		t.Fatal("restore preview failed")
	}
	var preview api.RestorePreview
	if json.Unmarshal([]byte(out), &preview) != nil || !preview.CanApply {
		t.Fatal("invalid CLI preview")
	}
	var list api.BackupList
	code, out = run("profile", "list-backups")
	json.Unmarshal([]byte(out), &list)
	if code != 0 || len(list.Backups) != 0 {
		t.Fatal("preview wrote a recovery point")
	}
	if code, _ := run("profile", "restore", "--apply"); code != ExitUsage {
		t.Fatal("apply without review accepted")
	}
	if code, _ := run("profile", "restore", "--apply", "--preview", preview.PreviewID, "--dry-run"); code != ExitDryRun {
		t.Fatal("restore dry run failed")
	}
	code, out = run("profile", "restore", "--apply", "--preview", preview.PreviewID)
	if code != 0 {
		t.Fatal("confirmed restore failed")
	}
	var result api.RestoreResult
	json.Unmarshal([]byte(out), &result)
	if !result.Applied || result.BackupID == "" {
		t.Fatal("restore lacks recovery point")
	}
	code, out = run("profile", "list-backups")
	json.Unmarshal([]byte(out), &list)
	if code != 0 || len(list.Backups) != 1 {
		t.Fatal("recovery history missing")
	}
}
