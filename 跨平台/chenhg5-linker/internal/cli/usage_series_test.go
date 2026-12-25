package cli

import (
	"strings"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
)

func TestSpark(t *testing.T) {
	got := spark([]api.UsagePoint{{}, {Down: 1}, {Down: 50}, {Up: 50, Down: 50}})
	r := []rune(got)
	if len(r) != 4 || r[0] != ' ' || r[3] != '█' || r[1] >= r[2] {
		t.Fatalf("spark = %q", got)
	}
}

func TestHumanUsageSeries(t *testing.T) {
	var b strings.Builder
	humanUsageSeries(&b, api.UsageSeries{By: "device", Range: "today", Up: 1, Down: 2048,
		Total: []api.UsagePoint{{Down: 2048}},
		Items: []api.UsageSeriesItem{{Name: "192.168.1.20", Label: "iPhone", Down: 2048, Series: []api.UsagePoint{{Down: 2048}}}}})
	if out := b.String(); !strings.Contains(out, "iPhone (192.168.1.20)") || !strings.Contains(out, "by device · today") {
		t.Fatalf("output:\n%s", out)
	}
}

func TestHumanAgo(t *testing.T) {
	for d, want := range map[time.Duration]string{
		10 * time.Second: "just now",
		5 * time.Minute:  "5 min ago",
		3 * time.Hour:    "3 h ago",
		72 * time.Hour:   "3 days ago",
	} {
		if got := humanAgo(d); got != want {
			t.Errorf("humanAgo(%v) = %q, want %q", d, got, want)
		}
	}
}
