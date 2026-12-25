package daemon

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/netaudit"
)

func TestNetworkAuditDefaultRedactionAndValidation(t *testing.T) {
	calls := 0
	s, err := New(Config{Home: t.TempDir(), Core: nopCore{}, SystemProxy: nopProxy{}, NetworkAudit: func(_ context.Context, targets []string) netaudit.Report {
		calls++
		return netaudit.Report{Supported: true, Platform: "darwin", Snapshot: netaudit.Snapshot{Interfaces: []netaudit.Interface{{Name: "utun1", Addresses: []string{"192.168.42.77"}}}}}
	}})
	if err != nil {
		t.Fatal(err)
	}
	h := Handler(s, "test-token")
	req := httptest.NewRequest("GET", "/v1/net/audit", nil)
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized || calls != 0 {
		t.Fatal("unauthenticated audit collected host data")
	}
	call := func(path string) *httptest.ResponseRecorder {
		req := httptest.NewRequest("GET", path, nil)
		req.Header.Set("Authorization", "Bearer test-token")
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		return rec
	}
	r := call("/v1/net/audit")
	if r.Code != 200 || strings.Contains(r.Body.String(), "192.168.42.77") {
		t.Fatal(r.Code, r.Body.String())
	}
	var out netaudit.Report
	if json.Unmarshal(r.Body.Bytes(), &out) != nil || !out.Redacted {
		t.Fatal("not redacted")
	}
	r = call("/v1/net/audit?redact=false&target=::1")
	if r.Code != 200 || !strings.Contains(r.Body.String(), "192.168.42.77") {
		t.Fatal(r.Code, r.Body.String())
	}
	before := calls
	r = call("/v1/net/audit?target=--help")
	if r.Code != 400 || calls != before {
		t.Fatal("invalid command-like target accepted")
	}
	r = call("/v1/net/audit?target=private.example")
	if r.Code != 400 || calls != before {
		t.Fatal("DNS name triggered collection")
	}
}

type stopRecoveryFailure struct{ nopCore }

func (stopRecoveryFailure) Stop() error { return errors.New("DNS recovery pending") }
func TestStopRecoveryFailurePersistsOffIntent(t *testing.T) {
	s, err := New(Config{Home: t.TempDir(), Core: stopRecoveryFailure{}, SystemProxy: nopProxy{}})
	if err != nil {
		t.Fatal(err)
	}
	s.st.Running = true
	if _, err := s.Stop(); err == nil {
		t.Fatal("stop recovery failure hidden")
	}
	if s.st.Running || s.lastErr == "" {
		t.Fatal("lost stop intent or recovery error")
	}
}
