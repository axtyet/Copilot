package integration

import (
	"context"
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core/singbox"
	"github.com/chenhg5/linker/internal/daemon"
	"github.com/chenhg5/linker/internal/netaudit"
)

func TestNetworkAuditCLIAndBypassDryRun(t *testing.T) {
	home := t.TempDir()
	sys := &fakeProxy{}
	svc, err := daemon.New(daemon.Config{Home: home, Core: singbox.New(), SystemProxy: sys, NetworkAudit: func(_ context.Context, ips []string) netaudit.Report {
		return netaudit.Report{Supported: true, Platform: "darwin", Snapshot: netaudit.Snapshot{Interfaces: []netaudit.Interface{{Name: "utun9", Addresses: []string{"192.168.42.77"}}}}, Findings: []netaudit.Finding{}}
	}})
	if err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewServer(daemon.Handler(svc, "test"))
	defer srv.Close()
	defer svc.Shutdown()
	ep, _ := json.Marshal(daemon.Endpoint{Addr: strings.TrimPrefix(srv.URL, "http://"), Token: "test"})
	if err := os.WriteFile(daemon.EndpointPath(home), ep, 0600); err != nil {
		t.Fatal(err)
	}
	h := &harness{t: t, home: home, sys: sys, svc: svc}
	var r api.NetworkAudit
	h.ok(&r, "net", "audit")
	if !r.Redacted || r.Snapshot.Interfaces[0].Addresses[0] == "192.168.42.77" {
		t.Fatal("default CLI export was not redacted")
	}
	h.ok(&r, "net", "audit", "--redact=false", "--target", "::1")
	if r.Redacted || r.Snapshot.Interfaces[0].Addresses[0] != "192.168.42.77" {
		t.Fatal("raw option failed")
	}
	before, err := os.ReadFile(filepath.Join(home, "profile.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	if code, _, _ := h.run("settings", "set", "--tailscale-bypass", "true", "--dry-run"); code != 10 {
		t.Fatalf("dry-run exit %d", code)
	}
	after, _ := os.ReadFile(filepath.Join(home, "profile.yaml"))
	if string(before) != string(after) {
		t.Fatal("dry run modified profile")
	}
	h.ok(nil, "settings", "set", "--tailscale-bypass", "true")
	var settings api.Settings
	h.ok(&settings, "settings", "show")
	if settings.TUNPreserveTailscale == nil || !*settings.TUNPreserveTailscale {
		t.Fatal("bypass not saved")
	}
	if sys.st.Enabled || svc.Status().TUN || svc.Status().Running {
		t.Fatal("bypass setting enabled core or system proxy")
	}
}
