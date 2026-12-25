package daemon

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/migration"
)

func migrationService(t *testing.T, format string) (*Service, string) {
	t.Helper()
	s, _ := newBackupService(t)
	home := t.TempDir()
	var path, body string
	if format == "surge" {
		path = filepath.Join(home, "Library", "Application Support", "com.nssurge.surge-mac", "Example.conf")
		body = "[Proxy]\nExample = http, 192.0.2.1, 8080, password=fixture-private\n[Rule]\nFINAL,Example\n"
	} else {
		path = filepath.Join(home, ".config", "clash", "config.yaml")
		body = "proxies: [{name: Example, type: http, server: 192.0.2.1, port: 8080, password: fixture-private}]\nproxy-groups: [{name: Imported, type: select, proxies: [Example]}]\nrules: [\"MATCH,Imported\"]\n"
	}
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(body), 0600); err != nil {
		t.Fatal(err)
	}
	s.migration.sources = migration.New(migration.Options{Home: home, Platform: "darwin"})
	return s, path
}

func TestProfileMigrationPreviewBackupAndReadOnlySources(t *testing.T) {
	for _, format := range []string{"surge", "clash"} {
		t.Run(format, func(t *testing.T) {
			s, path := migrationService(t, format)
			original, _ := os.ReadFile(path)
			info, _ := os.Stat(path)
			rev := s.rev
			list := s.DetectProfiles()
			if len(list.Profiles) != 1 || !list.Profiles[0].Available {
				t.Fatal("missing source metadata")
			}
			data, _ := json.Marshal(list)
			if strings.Contains(string(data), "fixture-private") || strings.Contains(string(data), path) {
				t.Fatal("detection exposed source contents or paths")
			}
			id := list.Profiles[0].ID
			if _, err := s.MigrateProfile(api.ProfileMigration{ID: path, DryRun: true}); err == nil {
				t.Fatal("arbitrary path accepted")
			}
			if _, err := s.MigrateProfile(api.ProfileMigration{ID: id}); err == nil {
				t.Fatal("import accepted without preview")
			}
			preview, err := s.MigrateProfile(api.ProfileMigration{ID: id, DryRun: true})
			if err != nil || preview.PreviewID == "" || preview.Proxies != 1 {
				t.Fatal("preview failed")
			}
			if s.rev != rev || len(points(t, s).Backups) != 0 {
				t.Fatal("preview wrote configuration or a backup")
			}
			data, _ = json.Marshal(preview)
			if strings.Contains(string(data), "fixture-private") {
				t.Fatal("preview exposed credentials")
			}
			if _, err := s.MigrateProfile(api.ProfileMigration{ID: id, PreviewID: preview.PreviewID}); err != nil {
				t.Fatal(err)
			}
			if len(points(t, s).Backups) != 1 || s.rev == rev {
				t.Fatal("migration did not use one existing backup transaction")
			}
			if _, err := s.MigrateProfile(api.ProfileMigration{ID: id, PreviewID: preview.PreviewID}); err == nil {
				t.Fatal("preview reused")
			}
			after, _ := os.ReadFile(path)
			afterInfo, _ := os.Stat(path)
			if string(after) != string(original) || !afterInfo.ModTime().Equal(info.ModTime()) {
				t.Fatal("source application configuration was changed")
			}
		})
	}
}

func TestProfileMigrationRejectsChangedAndExpiredSources(t *testing.T) {
	s, path := migrationService(t, "surge")
	id := s.DetectProfiles().Profiles[0].ID
	p, err := s.MigrateProfile(api.ProfileMigration{ID: id, DryRun: true})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte("[Proxy]\nOther=http,192.0.2.2,8080\n[Rule]\nFINAL,Other\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := s.MigrateProfile(api.ProfileMigration{ID: id, PreviewID: p.PreviewID}); err == nil {
		t.Fatal("changed source accepted")
	}
	if len(points(t, s).Backups) != 0 {
		t.Fatal("stale preview wrote a recovery point")
	}
	p, err = s.MigrateProfile(api.ProfileMigration{ID: id, DryRun: true})
	if err != nil {
		t.Fatal(err)
	}
	v := s.migration.previews[p.PreviewID]
	v.until = time.Now().Add(-time.Minute)
	s.migration.previews[p.PreviewID] = v
	if _, err := s.MigrateProfile(api.ProfileMigration{ID: id, PreviewID: p.PreviewID}); err == nil {
		t.Fatal("expired preview accepted")
	}
}

func TestMigrationPreviewDoesNotReturnSkippedNodeContents(t *testing.T) {
	s, path := migrationService(t, "clash")
	body, _ := os.ReadFile(path)
	text := strings.Replace(string(body), "proxies: [", "proxies: [{name: 'vless://fixture-private@private.invalid:443', type: unsupported}, ", 1)
	if err := os.WriteFile(path, []byte(text), 0600); err != nil {
		t.Fatal(err)
	}
	id := s.DetectProfiles().Profiles[0].ID
	preview, err := s.MigrateProfile(api.ProfileMigration{ID: id, DryRun: true})
	if err != nil {
		t.Fatal(err)
	}
	encoded, _ := json.Marshal(preview)
	if strings.Contains(string(encoded), "fixture-private") || strings.Contains(string(encoded), "private.invalid") || len(preview.Dropped) == 0 {
		t.Fatal("skipped node data leaked or warning was lost")
	}
}
