package daemon

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"github.com/chenhg5/linker/internal/api"
)

func TestImportSurgeBackupAndDryRun(t *testing.T) {
	s, _ := newBackupService(t)
	before := s.rev
	listen := s.prof.Listen
	dns := s.prof.DNS
	conf := "[Proxy]\nExample = http, 192.0.2.1, 8080\n[Rule]\nFINAL,Example\n"
	if _, err := s.ImportSurge(api.SurgeImport{Conf: conf, DryRun: true}); err != nil {
		t.Fatal(err)
	}
	if s.rev != before || len(points(t, s).Backups) != 0 {
		t.Fatal("dry run modified configuration")
	}
	if _, err := s.ImportSurge(api.SurgeImport{Conf: conf}); err != nil {
		t.Fatal(err)
	}
	if s.prof.Listen != listen || len(s.prof.DNS.Direct) != len(dns.Direct) || len(points(t, s).Backups) != 1 {
		t.Fatal("import lost local settings or recovery point")
	}
	persisted, _ := os.ReadFile(filepath.Join(s.home, "profile.yaml"))
	rev := s.rev
	if _, err := s.ImportSurge(api.SurgeImport{Conf: "[Proxy]\nbroken = wrong"}); err == nil {
		t.Fatal("invalid config accepted")
	}
	after, _ := os.ReadFile(filepath.Join(s.home, "profile.yaml"))
	if rev != s.rev || string(after) != string(persisted) {
		t.Fatal("failed import modified profile")
	}
}

func TestSurgePolicyPathUsesExistingSubscriptionUpdater(t *testing.T) {
	s, _ := newBackupService(t)
	body := "[Proxy]\nRemote = http, 192.0.2.2, 8080\n"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.Write([]byte(body)) }))
	defer srv.Close()
	conf := "[Proxy Group]\nExternal = select, policy-path=" + srv.URL + "\n[Rule]\nFINAL,External\n"
	if _, err := s.ImportSurge(api.SurgeImport{Conf: conf}); err != nil {
		t.Fatal(err)
	}
	if len(s.prof.Subscriptions) != 1 {
		t.Fatal("missing subscription")
	}
	result, err := s.UpdateSubscriptions(context.Background(), nil)
	if err != nil || len(result) != 1 || result[0].Error != "" {
		t.Fatal("subscription refresh failed")
	}
	r, err := s.resolve(s.prof)
	if err != nil || len(r.Nodes) != 1 {
		t.Fatal("Surge nodes did not enter existing subscription cache")
	}
}
