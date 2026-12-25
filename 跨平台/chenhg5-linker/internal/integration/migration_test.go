package integration

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/migration"
)

func TestDetectedProfileMigrationCLI(t *testing.T) {
	home := t.TempDir()
	path := filepath.Join(home, ".config", "clash", "config.yaml")
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	body := []byte("proxies: [{name: Example, type: http, server: 192.0.2.1, port: 8080}]\nproxy-groups: [{name: Imported, type: select, proxies: [Example]}]\nrules: [\"MATCH,Imported\"]\n")
	if err := os.WriteFile(path, body, 0600); err != nil {
		t.Fatal(err)
	}
	info, _ := os.Stat(path)
	h := newHarness(t, migration.New(migration.Options{Home: home, Platform: "darwin"}))
	var detected api.ProfileDetection
	h.ok(&detected, "profile", "detect")
	if len(detected.Profiles) != 1 || !detected.Profiles[0].Available {
		t.Fatal("CLI did not detect fake source")
	}
	id := detected.Profiles[0].ID
	var before, after api.Profile
	h.ok(&before, "profile", "get")
	code, _, _ := h.run("profile", "migrate", "--from", id, "--dry-run")
	if code != 10 {
		t.Fatalf("dry-run exit %d", code)
	}
	h.ok(&after, "profile", "get")
	if before.Revision != after.Revision {
		t.Fatal("migration preview wrote configuration")
	}
	code, _, _ = h.run("profile", "migrate", "--from", path)
	if code == 0 {
		t.Fatal("CLI accepted arbitrary source path")
	}
	var result api.ProfileMigrationResult
	h.ok(&result, "profile", "migrate", "--from", id)
	if !result.Applied || result.Proxies != 1 || result.Groups != 1 {
		t.Fatal("CLI migration did not apply")
	}
	var backups api.BackupList
	h.ok(&backups, "profile", "list-backups")
	if len(backups.Backups) != 1 {
		t.Fatal("migration did not save exactly one recovery point")
	}
	if h.svc.Status().Running || h.sys.st.Enabled {
		t.Fatal("migration activated the core or system proxy")
	}
	afterInfo, _ := os.Stat(path)
	afterBody, _ := os.ReadFile(path)
	if !afterInfo.ModTime().Equal(info.ModTime()) || string(afterBody) != string(body) {
		t.Fatal("source file changed")
	}
}
