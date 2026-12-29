package daemon

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/i18n"
)

// A phone woken in the background fetches what is due and tells each
// trouble once: also after an update, and again when it comes back.
func TestBackgroundUpdateTellsTroublesOnce(t *testing.T) {
	var used atomic.Int64
	var fetched atomic.Int32
	used.Store(95)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fetched.Add(1)
		w.Header().Set("Subscription-Userinfo", fmt.Sprintf("upload=0; download=%d; total=100", used.Load()))
		fmt.Fprintln(w, "socks5://10.0.0.1:1080#hk-01")
	}))
	defer srv.Close()
	s, _ := newHistService(t)
	ctx := context.Background()
	if _, err := s.AddSubscription(ctx, subReq("air", srv.URL+"/sub", true)); err != nil {
		t.Fatal(err)
	}
	due := func() {
		s.mu.Lock()
		defer s.mu.Unlock()
		c := s.loadSub("air")
		c.UpdatedAt = time.Now().Add(-1000 * time.Hour)
		if err := s.saveSub("air", c); err != nil {
			t.Fatal(err)
		}
	}
	// Not allowed to show any, or switched off: kept for later.
	if n := s.BackgroundUpdate(ctx, i18n.En, false); n != nil {
		t.Fatalf("told without permission: %+v", n)
	}
	off := api.NotificationSettings{Settings: map[string]bool{api.NoteSubscription: false}}
	if _, err := s.SetNotifications(off); err != nil {
		t.Fatal(err)
	}
	if n := s.BackgroundUpdate(ctx, i18n.En, true); n != nil {
		t.Fatalf("told while switched off: %+v", n)
	}
	off.Settings[api.NoteSubscription] = true
	if _, err := s.SetNotifications(off); err != nil {
		t.Fatal(err)
	}
	n := s.BackgroundUpdate(ctx, i18n.Zh, true)
	if len(n) != 1 || n[0].Subject != "air" || n[0].Title != "订阅流量快用完" || !strings.Contains(n[0].Body, "air") {
		t.Fatalf("low: %+v", n)
	}
	before := fetched.Load()
	due()
	if n := s.BackgroundUpdate(ctx, i18n.En, true); n != nil {
		t.Fatalf("told again: %+v", n)
	}
	if fetched.Load() != before+1 {
		t.Fatalf("a due subscription was fetched %d times", fetched.Load()-before)
	}
	for _, step := range []struct {
		used  int64
		title string
	}{{100, "Subscription out of data"}, {5, ""}, {95, "Subscription data running low"}} {
		used.Store(step.used)
		due()
		n := s.BackgroundUpdate(ctx, i18n.En, true)
		if step.title == "" && n != nil || step.title != "" && (len(n) != 1 || n[0].Title != step.title) {
			t.Fatalf("%d%% used: %+v, want %q", step.used, n, step.title)
		}
	}
}

func TestSubTroubleFailing(t *testing.T) {
	now := time.Now()
	day := now.Add(-25 * time.Hour)
	for _, c := range []struct {
		name string
		c    subCache
		want string
	}{
		{"once", subCache{Failures: 1, UpdatedAt: day}, ""},
		{"offline for an hour", subCache{Failures: 4, UpdatedAt: now.Add(-time.Hour)}, ""},
		{"for a day", subCache{Failures: 3, UpdatedAt: day}, subFailing},
		{"the plan says why", subCache{Failures: 9, UpdatedAt: day, Usage: &subUsage{Expire: now.Add(-time.Hour)}}, subExpired},
	} {
		if got := subTrouble(&c.c, now); got != c.want {
			t.Errorf("%s: %q, want %q", c.name, got, c.want)
		}
	}
}

// The system's time is up in the middle of a download: that is no failure
// of the provider, and the answer does not wait for it.
func TestBackgroundUpdateStopsInTime(t *testing.T) {
	var slow atomic.Bool
	release := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if slow.Load() {
			select {
			case <-release:
			case <-r.Context().Done():
			}
			return
		}
		fmt.Fprintln(w, "socks5://10.0.0.1:1080#hk-01")
	}))
	defer srv.Close()
	defer close(release)
	s, _ := newHistService(t)
	if _, err := s.AddSubscription(context.Background(), subReq("air", srv.URL+"/sub", true)); err != nil {
		t.Fatal(err)
	}
	s.mu.Lock()
	c := s.loadSub("air")
	c.UpdatedAt = time.Now().Add(-1000 * time.Hour)
	err := s.saveSub("air", c)
	s.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	slow.Store(true)
	ctx, cancel := context.WithCancel(context.Background())
	time.AfterFunc(200*time.Millisecond, cancel)
	start := time.Now()
	s.BackgroundUpdate(ctx, i18n.En, true)
	if d := time.Since(start); d > 5*time.Second {
		t.Fatalf("took %v", d)
	}
	s.autoRun.Lock() // the update has ended
	defer s.autoRun.Unlock()
	if f := s.Subscriptions(false)[0].Failures; f != 0 {
		t.Fatalf("counted %d failures", f)
	}
}
