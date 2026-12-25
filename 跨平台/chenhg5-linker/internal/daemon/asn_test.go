package daemon

import (
	"context"
	"errors"
	"io"
	"net/http"
	"os"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/profile"
	"github.com/chenhg5/linker/internal/route"
)

type asnTransport func(*http.Request) (*http.Response, error)

func (f asnTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestASNUsesRuleListDownloadCacheAndRefresh(t *testing.T) {
	s := siteService(t)
	s.prof.Rules = []string{"IP-ASN,13335,DIRECT", "NOT,((IP-ASN,13335)),REJECT", "MATCH,Proxy"}
	name := profile.ASNRuleSetName("13335")
	if due := s.dueRuleLists(); len(due) != 1 || due[0] != name {
		t.Fatalf("due %v", due)
	}
	if _, res, _, err := s.build(s.prof); err != nil || len(res.Warnings) == 0 {
		t.Fatalf("missing ASN must warn and still compile: %v %v", res, err)
	}
	body := `{"version":2,"rules":[{"ip_cidr":["1.1.1.0/24","2606:4700::/32"]}]}`
	fail := false
	calls := 0
	s.http = &http.Client{Transport: asnTransport(func(r *http.Request) (*http.Response, error) {
		calls++
		if r.URL.String() != "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/sing/asn/AS13335.json" {
			t.Errorf("unexpected ASN URL %s", r.URL.Host)
		}
		if fail {
			return nil, errors.New("offline")
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
	})}
	results, err := s.UpdateRuleLists(context.Background(), nil)
	if err != nil || len(results) != 1 || results[0].Error != "" || calls != 1 {
		t.Fatalf("update %+v %v calls=%d", results, err, calls)
	}
	file := s.ruleSetFiles(s.prof)[name]
	if file.Format != "source" {
		t.Fatalf("file %+v", file)
	}
	st, err := os.Stat(file.Path)
	if err != nil {
		t.Fatal(err)
	}
	if runtime.GOOS != "windows" && st.Mode().Perm() != 0600 {
		t.Fatalf("cache permissions %v %v", st, err)
	}
	if due := s.dueRuleLists(); len(due) != 0 {
		t.Fatalf("fresh data due %v", due)
	}
	m := s.ruleListMeta(name)
	m.UpdatedAt = time.Now().Add(-25 * time.Hour)
	s.saveRuleListMeta(name, m)
	if due := s.dueRuleLists(); len(due) != 1 {
		t.Fatalf("daily data not due %v", due)
	}
	ex, err := s.Explain(context.Background(), api.ExplainRequest{Request: route.Request{Host: "1.1.1.1"}})
	if err != nil || ex.Policy != "DIRECT" || len(ex.Uncertain) != 0 {
		t.Fatalf("cached offline explain %+v %v", ex, err)
	}
	old, _ := os.ReadFile(file.Path)
	fail = true
	results, err = s.UpdateRuleLists(context.Background(), nil)
	if err != nil || results[0].Error == "" {
		t.Fatalf("failed update %+v %v", results, err)
	}
	after, _ := os.ReadFile(file.Path)
	if string(old) != string(after) {
		t.Fatal("failed refresh discarded last good ASN data")
	}
	if due := s.dueRuleLists(); len(due) != 0 {
		t.Fatal("failed update must back off")
	}
	fail = false
	body = `{"version":2,"rules":[{"domain":["example.com"]}]}`
	results, err = s.UpdateRuleLists(context.Background(), nil)
	if err != nil || results[0].Error == "" {
		t.Fatalf("invalid ASN accepted %+v %v", results, err)
	}
	after, _ = os.ReadFile(file.Path)
	if string(old) != string(after) {
		t.Fatal("invalid update replaced last good ASN data")
	}
}
