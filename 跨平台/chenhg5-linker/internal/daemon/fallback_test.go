package daemon

import (
	"os"
	"strings"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core"
)

func TestFallbackSwitchEvents(t *testing.T) {
	s := &Service{}
	g := func(sel string, down map[string]string) []core.GroupState {
		return []core.GroupState{{Name: "Backup", Type: "fallback", Members: []string{"HK", "JP", "US"}, Selected: sel, Unhealthy: down},
			{Name: "Proxy", Type: "select", Members: []string{"HK"}, Selected: "HK"}}
	}
	s.noteFallback(g("HK", nil))                                                                // first look: nothing to log
	s.noteFallback(g("HK", nil))                                                                // no change
	s.noteFallback(g("JP", map[string]string{"HK": "3 connection failures in a row: refused"})) // down
	s.noteFallback(g("HK", nil))                                                                // back
	s.noteFallback(nil)                                                                         // core stopped: forget
	s.noteFallback(g("JP", nil))                                                                // first look again
	var texts []string
	for _, e := range s.Events(0).Events {
		texts = append(texts, e.Kind+" "+e.Text)
	}
	want := "select Backup: HK stopped answering; now on JP\nselect Backup: JP → HK (fallback: HK is back)"
	if strings.Join(texts, "\n") != want {
		t.Fatalf("events:\n%s", strings.Join(texts, "\n"))
	}
}

func TestSmartSwitchEvents(t *testing.T) {
	s := &Service{home: t.TempDir()}
	if _, err := s.SetNotifications(api.NotificationSettings{Settings: map[string]bool{api.NoteSmart: true}}); err != nil {
		t.Fatal(err)
	}
	t0 := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	g := func(sw *core.GroupSwitch) []core.GroupState {
		return []core.GroupState{{Name: "Auto", Type: "smart", Members: []string{"HK", "JP"}, Selected: "HK", LastSwitch: sw}}
	}
	better := &core.GroupSwitch{From: "HK", To: "JP", Reason: "JP 85 (99% success, 110 ms) scores better than HK 70 (90% success, 160 ms)", At: t0}
	down := &core.GroupSwitch{From: "JP", To: "HK", Reason: "JP is down (3 connection failures in a row); HK 70 (90% success, 160 ms)", Failover: true, At: t0.Add(time.Minute)}
	s.noteFallback(g(nil))    // first look, no switch yet
	s.noteFallback(g(better)) // a switch to a better member
	s.noteFallback(g(better)) // the same one again: nothing new
	s.noteFallback(g(down))   // a failover
	s.noteFallback(nil)       // core stopped
	s.noteFallback(g(down))   // first look after a restart: not news
	evs := s.Events(0).Events
	if len(evs) != 2 {
		t.Fatalf("events: %+v", evs)
	}
	if e := evs[0]; e.Code != api.EvGroupSmart || e.Args["group"] != "Auto" || e.Args["from"] != "HK" || e.Args["to"] != "JP" || e.Args["reason"] != better.Reason ||
		e.Text != "Auto: HK → JP (smart: "+better.Reason+")" {
		t.Fatalf("better: %+v", e)
	}
	if e := evs[1]; e.Code != api.EvGroupFailover || e.Args["from"] != "JP" || e.Args["to"] != "HK" {
		t.Fatalf("failover: %+v", e)
	}
	// group.smart is notified when its kind is on; failover stays off.
	if n := s.Notifications(0); len(n.Recent) != 1 || n.Recent[0].Code != api.EvGroupSmart || n.Recent[0].Page != "locations" {
		t.Fatalf("notifications: %+v", n.Recent)
	}
}

// TestNoHomeWritesNothing: a Service without a home (as tests make) must
// not write its state into the working directory.
func TestNoHomeWritesNothing(t *testing.T) {
	dir := t.TempDir()
	t.Chdir(dir)
	s := &Service{}
	if _, err := s.SetNotifications(api.NotificationSettings{Settings: map[string]bool{api.NoteSmart: true}}); err != nil {
		t.Fatal(err)
	}
	s.saveState()
	if es, _ := os.ReadDir(dir); len(es) != 0 {
		t.Fatalf("wrote into the working directory: %v", es)
	}
	if n := s.Notifications(0); !n.Settings[api.NoteSmart] {
		t.Fatal("setting not kept in memory")
	}
}
