package daemon

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
)

type startCountCore struct {
	fakeCore
	starts *int
	fail   *bool
}

func (c startCountCore) Start(b []byte) error {
	*c.starts++
	if *c.fail {
		return errors.New("no")
	}
	return c.fakeCore.Start(b)
}

// An update that brings the lines in use already leaves the running core,
// and the connections through it, alone; one with other lines reloads it,
// and so does the next one when that failed.
func TestUnchangedSubscriptionKeepsConnections(t *testing.T) {
	var lines atomic.Value
	lines.Store("socks5://10.0.0.1:1080#hk-01")
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Subscription-Userinfo", "upload=0; download=5; total=100")
		fmt.Fprintln(w, lines.Load())
	}))
	defer srv.Close()
	on, starts, fail := true, 0, false
	home := t.TempDir()
	c := startCountCore{fakeCore: fakeCore{on: &on}, starts: &starts, fail: &fail}
	open := func() *Service {
		s, err := New(Config{Home: home, Core: c, SystemProxy: nopProxy{}})
		if err != nil {
			t.Fatal(err)
		}
		return s
	}
	s := open()
	ctx := context.Background()
	if _, err := s.AddSubscription(ctx, subReq("air", srv.URL+"/sub", true)); err != nil {
		t.Fatal(err)
	}
	update := func(s *Service, want int, wantErr bool, what string) {
		t.Helper()
		before := starts
		if _, err := s.UpdateSubscriptions(ctx, nil); (err != nil) != wantErr {
			t.Fatalf("%s: %v", what, err)
		}
		if got := starts - before; got != want {
			t.Errorf("%s: the core started %d times, want %d", what, got, want)
		}
	}
	update(s, 0, false, "the same lines")
	s = open() // the cache read from its file
	update(s, 0, false, "the same lines after a restart")
	if u := s.Subscriptions(false)[0].Usage; u == nil || u.Used != 5 {
		t.Fatalf("usage %+v", u)
	}
	lines.Store("socks5://10.0.0.2:1080#hk-01")
	update(s, 1, false, "another address")
	fail = true
	lines.Store("socks5://10.0.0.3:1080#hk-01")
	update(s, 1, true, "a reload that fails")
	fail = false
	update(s, 1, false, "the same lines after it failed")
	update(s, 0, false, "and once more")
}
