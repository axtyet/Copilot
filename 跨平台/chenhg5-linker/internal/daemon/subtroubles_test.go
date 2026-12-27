package daemon

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
)

// What the apps count as a trouble (a plan alert, or three failed updates
// in a row) must go away with its cause.
func TestSubscriptionTroublesGoAwayWithTheirCause(t *testing.T) {
	fail, header := true, ""
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if fail {
			http.Error(w, "nope", http.StatusForbidden)
			return
		}
		if header != "" {
			w.Header().Set("Subscription-Userinfo", header)
		}
		fmt.Fprintln(w, "ss://YWVzLTI1Ni1nY206cHc=@h.example:8388#A")
	}))
	defer srv.Close()
	s, _ := newHistService(t)
	ctx := context.Background()
	if _, err := s.AddSubscription(ctx, subReq("air", srv.URL+"/sub", false)); err != nil {
		t.Fatal(err)
	}
	update := func() {
		t.Helper()
		if _, err := s.UpdateSubscriptions(ctx, nil); err != nil {
			t.Fatal(err)
		}
	}
	for range 3 {
		update()
	}
	if i := s.Subscriptions(false)[0]; i.Failures != 3 || i.LastError == "" {
		t.Fatalf("failing: %+v", i)
	}
	// It works again; the plan expired yesterday.
	fail, header = false, fmt.Sprintf("upload=1; download=2; total=0; expire=%d", time.Now().Add(-24*time.Hour).Unix())
	update()
	i := s.Subscriptions(false)[0]
	if i.Failures != 0 || i.LastError != "" || i.LastErrorCode != "" || i.Usage == nil || i.Usage.Alert != "expired" {
		t.Fatalf("after a good update: %+v %+v", i, i.Usage)
	}
	// Renewed, with neither a limit nor an end; then no word on the plan.
	for _, header = range []string{"upload=1; download=2; total=0; expire=0", "upload=1; download=2; total=; expire=", ""} {
		update()
		if i := s.Subscriptions(false)[0]; i.Usage != nil && i.Usage.Alert != "" {
			t.Fatalf("%q: alert %q", header, i.Usage.Alert)
		}
	}
	// Deleted, then added again under the same name: nothing is left over.
	fail = true
	for range 3 {
		update()
	}
	if _, err := s.RemoveSubscription(api.NamesRequest{Names: []string{"air"}}); err != nil {
		t.Fatal(err)
	}
	if l := s.Subscriptions(false); len(l) != 0 {
		t.Fatalf("deleted, still listed: %+v", l)
	}
	if _, err := s.AddSubscription(ctx, subReq("air", srv.URL+"/sub", false)); err != nil {
		t.Fatal(err)
	}
	if i := s.Subscriptions(false)[0]; i.Failures != 0 || i.LastError != "" {
		t.Fatalf("added again: %+v", i)
	}
}

// Quitting during an update is not the provider's failure.
func TestCancelledUpdateIsNoFailure(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		cancel()
		<-r.Context().Done()
	}))
	defer srv.Close()
	s, _ := newHistService(t)
	if _, err := s.AddSubscription(context.Background(), subReq("air", srv.URL+"/sub", false)); err != nil {
		t.Fatal(err)
	}
	if _, err := s.UpdateSubscriptions(ctx, nil); err != nil {
		t.Fatal(err)
	}
	if i := s.Subscriptions(false)[0]; i.Failures != 0 || i.LastError != "" {
		t.Fatalf("cancelled: %+v", i)
	}
}
