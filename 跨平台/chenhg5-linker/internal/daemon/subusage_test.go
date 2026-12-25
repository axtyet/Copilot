package daemon

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestParseUserinfo(t *testing.T) {
	u, ok := parseUserinfo("upload=455727941; download=6174315083; total=1073741824000; expire=1798761600")
	if !ok || u.Upload != 455727941 || u.Download != 6174315083 || u.Total != 1073741824000 || u.Expire.Unix() != 1798761600 {
		t.Fatalf("%+v %v", u, ok)
	}
	// Spaces, case, floats, a missing expire, junk.
	u, ok = parseUserinfo(" Upload = 1.5e+3 ;DOWNLOAD=2048; total=; foo=bar; expire=0")
	if !ok || u.Upload != 1500 || u.Download != 2048 || u.Total != 0 || !u.Expire.IsZero() {
		t.Fatalf("%+v %v", u, ok)
	}
	if _, ok := parseUserinfo("nothing here"); ok {
		t.Fatal("junk parsed")
	}
	if parseUpdateInterval("24") != "24h0m0s" || parseUpdateInterval("0.5") != "30m0s" || parseUpdateInterval("x") != "" {
		t.Fatal(parseUpdateInterval("24"), parseUpdateInterval("0.5"))
	}
}

func TestSubAlert(t *testing.T) {
	now := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	gb := int64(1 << 30)
	for _, c := range []struct {
		u    subUsage
		want string
	}{
		{subUsage{Download: 10 * gb, Total: 100 * gb, Expire: now.Add(30 * 24 * time.Hour)}, ""},
		{subUsage{Download: 95 * gb, Total: 100 * gb}, subLow},
		{subUsage{Download: 100 * gb, Total: 100 * gb}, subExhausted},
		{subUsage{Total: 100 * gb, Expire: now.Add(3 * 24 * time.Hour)}, subExpiring},
		{subUsage{Total: 100 * gb, Expire: now.Add(-time.Hour)}, subExpired},
		{subUsage{Download: 5 * gb}, ""}, // no limit, no expiry
	} {
		if got := subAlert(c.u, now); got != c.want {
			t.Errorf("%+v: %q, want %q", c.u, got, c.want)
		}
	}
	days := *usageInfo(&subUsage{Expire: now.Add(36 * time.Hour)}, now).DaysLeft
	if days != 2 {
		t.Fatalf("days left = %d", days)
	}
}

// A provider that reports its plan: usage reaches the API, the provider's
// suggested interval too, and each plan alert is logged once.
func TestSubscriptionUsageFromProvider(t *testing.T) {
	expire := time.Now().Add(3 * 24 * time.Hour).Unix()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Subscription-Userinfo", fmt.Sprintf("upload=1073741824; download=9663676416; total=107374182400; expire=%d", expire))
		w.Header().Set("Profile-Update-Interval", "12")
		fmt.Fprintln(w, "socks5://10.0.0.1:1080#hk-01")
	}))
	defer srv.Close()
	s, _ := newHistService(t)
	if _, err := s.AddSubscription(context.Background(), subReq("air", srv.URL+"/sub?token="+subToken, true)); err != nil {
		t.Fatal(err)
	}
	info := s.Subscriptions(false)[0]
	u := info.Usage
	if u == nil || u.Used != 10<<30 || u.Remaining != 90<<30 || u.Alert != subExpiring || u.DaysLeft == nil || *u.DaysLeft != 3 || info.SuggestedInterval != "12h0m0s" {
		t.Fatalf("usage = %+v suggested %q", u, info.SuggestedInterval)
	}
	// AddSubscription fetched it without going through an update: the
	// first update logs the alert, the next one does not repeat it.
	for range 2 {
		if _, err := s.UpdateSubscriptions(context.Background(), []string{"air"}); err != nil {
			t.Fatal(err)
		}
	}
	if n := strings.Count(eventText(s.Events(50)), "air: the plan expires on"); n != 1 {
		t.Fatalf("alert logged %d times:\n%s", n, eventText(s.Events(50)))
	}
}
