package daemon

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
)

const subToken = "SECRETTOKEN1234567890"

// closedURL is a subscription URL nothing listens on, so fetching it fails
// with Go's usual error quoting the whole URL.
func closedURL(t *testing.T) string {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := ln.Addr().String()
	ln.Close()
	return "http://" + addr + "/api/v1/client/subscribe/abcdefghijklmnop?token=" + subToken + "&flag=clash"
}

func leaks(s string) bool {
	return strings.Contains(s, subToken) || strings.Contains(s, "abcdefghijklmnop") || strings.Contains(s, "/api/v1/client")
}

func TestSubscriptionErrorsHideTheURL(t *testing.T) {
	s, _ := newHistService(t)
	u := closedURL(t)
	if _, err := s.AddSubscription(context.Background(), subReq("air", u, false)); err != nil {
		t.Fatal(err)
	}
	res, err := s.UpdateSubscriptions(context.Background(), []string{"air"})
	if err != nil || len(res) != 1 || res[0].Error == "" {
		t.Fatalf("update: %+v %v", res, err)
	}
	if leaks(res[0].Error) {
		t.Fatalf("result error leaks the URL: %s", res[0].Error)
	}
	// Adding with update=true fails with the same kind of error.
	if _, err := s.AddSubscription(context.Background(), subReq("air2", u, true)); err == nil || leaks(err.Error()) {
		t.Fatalf("add error: %v", err)
	}

	list := s.Subscriptions(false)
	b, _ := json.Marshal(list)
	if leaks(string(b)) || list[0].URL != MaskURL(u) || list[0].Failures != 1 || list[0].LastAttempt == "" || list[0].LastError == "" {
		t.Fatalf("list: %s", b)
	}
	if full := s.Subscriptions(true); full[0].URL != u {
		t.Fatalf("secrets=true URL = %q", full[0].URL)
	}
	ev, _ := json.Marshal(s.Events(50))
	if leaks(string(ev)) || !strings.Contains(string(ev), "air: update failed") {
		t.Fatalf("events: %s", ev)
	}
	file, _ := os.ReadFile(s.subPath("air"))
	if leaks(string(file)) {
		t.Fatalf("cache file: %s", file)
	}
}

func TestOldCachedErrorsAreScrubbed(t *testing.T) {
	s, _ := newHistService(t)
	u := closedURL(t)
	if _, err := s.AddSubscription(context.Background(), subReq("air", u, false)); err != nil {
		t.Fatal(err)
	}
	old := fmt.Sprintf("last_error: 'Get \"%s\": dial tcp: connection refused'\n", u)
	if err := os.MkdirAll(filepath.Dir(s.subPath("air")), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(s.subPath("air"), []byte(old), 0o600); err != nil {
		t.Fatal(err)
	}
	s.mu.Lock()
	delete(s.subs, "air")
	s.mu.Unlock()
	got := s.Subscriptions(false)[0].LastError
	if leaks(got) || !strings.Contains(got, "connection refused") {
		t.Fatalf("scrubbed = %q", got)
	}
}

func TestSubError(t *testing.T) {
	u := "https://sub.example.com/link/abcdefghijklmnop?token=" + subToken
	err := &url.Error{Op: "Get", URL: u, Err: errors.New("dial tcp: lookup sub.example.com: no such host")}
	if got := subError(err, u); got != "dial tcp: lookup sub.example.com: no such host" {
		t.Fatalf("subError = %q", got)
	}
	// A redirect to another URL with a token, and the token on its own.
	msg := subError(fmt.Errorf("stopped after redirect to https://cdn.example.net/x?k=%s; token %s", subToken, subToken), u)
	if leaks(msg) || !strings.Contains(msg, "https://cdn.example.net/…") {
		t.Fatalf("scrub = %q", msg)
	}
	if MaskURL(u) != "https://sub.example.com/…" || MaskURL("not a url") != "…" {
		t.Fatal(MaskURL(u))
	}
}

func TestSubRetryAfter(t *testing.T) {
	h := time.Hour
	for _, c := range []struct {
		failures int
		iv, want time.Duration
	}{{0, 12 * h, 12 * h}, {1, 12 * h, 5 * time.Minute}, {2, 12 * h, 10 * time.Minute}, {4, 12 * h, 40 * time.Minute}, {20, 12 * h, 12 * h}, {3, 15 * time.Minute, 15 * time.Minute}} {
		if got := subRetryAfter(c.failures, c.iv); got != c.want {
			t.Errorf("subRetryAfter(%d, %v) = %v, want %v", c.failures, c.iv, got, c.want)
		}
	}
}

// A failing provider is not asked every minute.
func TestAutoUpdateBacksOff(t *testing.T) {
	var hits atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		http.Error(w, "nope", http.StatusForbidden)
	}))
	defer srv.Close()
	s, _ := newHistService(t)
	add := subReq("air", srv.URL+"/sub?token="+subToken, false)
	add.Interval = "12h"
	if _, err := s.AddSubscription(context.Background(), add); err != nil {
		t.Fatal(err)
	}
	s.AutoUpdate(context.Background()) // never fetched: due
	s.AutoUpdate(context.Background()) // failed just now: not due
	if n := hits.Load(); n != 1 {
		t.Fatalf("hits after two rounds = %d, want 1", n)
	}
	s.mu.Lock()
	c := s.loadSub("air")
	c.LastAttempt = time.Now().Add(-6 * time.Minute) // past the 5 minute wait
	s.mu.Unlock()
	s.AutoUpdate(context.Background())
	if n := hits.Load(); n != 2 {
		t.Fatalf("hits after the wait = %d, want 2", n)
	}
	s.mu.Lock()
	c = s.loadSub("air")
	c.LastAttempt = time.Now().Add(-6 * time.Minute) // second failure waits 10 minutes
	s.mu.Unlock()
	s.AutoUpdate(context.Background())
	if n := hits.Load(); n != 2 || s.Subscriptions(false)[0].Failures != 2 {
		t.Fatalf("hits = %d failures = %d", n, s.Subscriptions(false)[0].Failures)
	}
}

func subReq(name, u string, update bool) api.SubscriptionAdd {
	var r api.SubscriptionAdd
	r.Name, r.URL, r.Update = name, u, update
	return r
}
