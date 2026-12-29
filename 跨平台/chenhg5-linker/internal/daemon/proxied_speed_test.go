package daemon

import (
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/core"
)

// The speed through lines leaves direct and refused connections out, keeps
// the bytes of one that closed between two looks, does not take what a
// connection moved before the first look for speed, and ends with the core.
func TestProxiedSpeed(t *testing.T) {
	s, h := newHistService(t)
	now := time.Now()
	h.open = []core.Connection{
		{ID: "line", Chain: []string{"Proxy", "jp"}, Upload: 50, Download: 9_000_000, Start: now.Add(-time.Hour)},
		{ID: "direct", Chain: []string{"DIRECT"}, Download: 1000, Start: now},
	}
	want := func(when string, up, down int64) {
		t.Helper()
		tr := s.Traffic()
		if tr.ProxiedUpBPS != up || tr.ProxiedDownBPS != down {
			t.Fatalf("%s: up %d down %d, want %d %d", when, tr.ProxiedUpBPS, tr.ProxiedDownBPS, up, down)
		}
	}
	s.sampleUsage(now)
	want("first look", 0, 0)

	h.open[0].Upload += 200
	h.open[0].Download += 4000
	h.open[1].Download += 1_000_000 // direct
	s.sampleUsage(now.Add(2 * time.Second))
	want("both moved", 100, 2000)

	// A list refresh right after: its bytes count in the next regular look.
	h.open[0].Download += 1000
	s.sampleUsage(now.Add(2100 * time.Millisecond))
	want("right after", 100, 2000)

	// One opened and closed in between counts too.
	h.closed = []core.Connection{
		{ID: "short", Chain: []string{"Proxy", "jp"}, Download: 5000, Start: now, End: now.Add(3 * time.Second)},
		{ID: "refused", Chain: []string{"REJECT"}, Download: 70, Start: now, End: now.Add(3 * time.Second)},
	}
	s.sampleUsage(now.Add(4 * time.Second))
	want("a short one", 0, 3000)

	s.sampleUsage(now.Add(6 * time.Second))
	want("idle", 0, 0)
	s.proxied.add(10, 10)
	s.proxied.reset()
	want("core off", 0, 0)
}
