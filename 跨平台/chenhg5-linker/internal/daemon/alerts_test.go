package daemon

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core"
)

// alertCore is a running core whose url-test groups, url-test results and
// Linker Helper can be changed by the test.
type alertCore struct {
	fakeCore
	groups *[]core.GroupState
	alive  map[string]bool // url-test results: false failed its last test; missing: no record
	helper *bool
}

func (c alertCore) Groups() ([]core.GroupState, error) { return *c.groups, nil }
func (c alertCore) URLTestAlive(tag string) (bool, bool) {
	a, ok := c.alive[tag]
	return a, ok
}
func (c alertCore) UseRemote(bool) error             { return nil }
func (c alertCore) Remoted() bool                    { return *c.helper }
func (c alertCore) HelperReady(context.Context) bool { return *c.helper }

func newAlertService(t *testing.T) (*Service, *[]core.GroupState, map[string]bool, *bool) {
	t.Helper()
	home := t.TempDir()
	if err := os.WriteFile(filepath.Join(home, "profile.yaml"), []byte(groupProfile), 0o600); err != nil {
		t.Fatal(err)
	}
	on, helper := true, true
	groups := &[]core.GroupState{{Name: "Auto", Type: "url-test", Members: []string{"hk", "jp"}, Selected: "hk"}}
	alive := map[string]bool{"hk": true, "jp": true}
	s, err := New(Config{Home: home, Core: alertCore{fakeCore: fakeCore{on: &on}, groups: groups, alive: alive, helper: &helper}, SystemProxy: nopProxy{}})
	if err != nil {
		t.Fatal(err)
	}
	return s, groups, alive, &helper
}

func codes(s *Service) []string {
	var out []string
	for _, e := range s.Events(0).Events {
		if e.Code != "" {
			out = append(out, e.Code)
		}
	}
	return out
}

func TestFailoverOnlyWhenTheOldLineFailed(t *testing.T) {
	s, groups, alive, _ := newAlertService(t)
	s.checkAlerts() // first look: nothing to compare with
	// A faster line: hk still answers. Not a failover.
	(*groups)[0].Selected = "jp"
	s.checkAlerts()
	if c := codes(s); len(c) != 0 {
		t.Fatalf("speed switch made %v", c)
	}
	// jp stops answering and the group goes back to hk: a failover.
	alive["jp"] = false
	(*groups)[0].Selected = "hk"
	s.checkAlerts()
	evs := s.Events(0).Events
	last := evs[len(evs)-1]
	if last.Code != api.EvGroupFailover || last.Args["group"] != "Auto" || last.Args["from"] != "jp" || last.Args["to"] != "hk" {
		t.Fatalf("event %+v", last)
	}
	// Failover is off by default: logged, not notified.
	if n := s.Notifications(0); len(n.Recent) != 0 || n.Settings[api.NoteFailover] {
		t.Fatalf("notifications %+v", n)
	}
	if _, err := s.SetNotifications(api.NotificationSettings{Settings: map[string]bool{api.NoteFailover: true}}); err != nil {
		t.Fatal(err)
	}
	alive["jp"] = true
	(*groups)[0].Selected = "jp"
	s.checkAlerts()
	alive["jp"] = false
	(*groups)[0].Selected = "hk"
	s.checkAlerts()
	n := s.Notifications(0)
	if len(n.Recent) != 1 || n.Recent[0].Code != api.EvGroupFailover || n.Recent[0].Page != "locations" {
		t.Fatalf("notifications %+v", n)
	}
}

func TestHelperLostOnlyAfterItAnswered(t *testing.T) {
	s, _, _, helper := newAlertService(t)
	s.prof.TUN = true
	*helper = false
	s.checkAlerts() // never answered since we looked: not "lost"
	if c := codes(s); len(c) != 0 {
		t.Fatalf("made %v", c)
	}
	*helper = true
	s.checkAlerts()
	*helper = false
	s.checkAlerts()
	n := s.Notifications(0)
	if len(n.Recent) != 1 || n.Recent[0].Code != api.EvHelperLost || n.Recent[0].Category != api.NoteEnhanced {
		t.Fatalf("notifications %+v", n)
	}
	// Still gone: not again.
	s.checkAlerts()
	if len(s.Notifications(0).Recent) != 1 {
		t.Fatal("notified again while still gone")
	}
	// Enhanced mode off: the helper is not watched.
	s.prof.TUN = false
	*helper = true
	s.checkAlerts()
	*helper = false
	s.checkAlerts()
	if len(s.Notifications(0).Recent) != 1 {
		t.Fatal("notified with enhanced mode off")
	}
}

func TestNotificationsSinceSettingsAndThrottle(t *testing.T) {
	s, _, _, _ := newAlertService(t)
	emit := func(name string) {
		s.eventCode("subscription", sum(api.EvSubLow, "%s: the plan has used 90%% of its data", "name", name))
	}
	emit("air")
	emit("air") // the same thing within the hour
	emit("sky")
	n := s.Notifications(0)
	if len(n.Recent) != 2 || n.Recent[0].ID >= n.Recent[1].ID || n.Recent[0].Args["name"] != "air" || n.Recent[0].Text != "air: the plan has used 90% of its data" {
		t.Fatalf("recent %+v", n.Recent)
	}
	if got := s.Notifications(n.Recent[0].ID).Recent; len(got) != 1 || got[0].Args["name"] != "sky" {
		t.Fatalf("since: %+v", got)
	}
	for _, c := range api.NoteCategories {
		if n.Settings[c] != api.NoteDefaults[c] {
			t.Fatalf("settings %v", n.Settings)
		}
	}
	// Off: no more; a dry run changes nothing; unknown categories are refused.
	if out, err := s.SetNotifications(api.NotificationSettings{Settings: map[string]bool{api.NoteSubscription: false}, DryRun: true}); err != nil || out.Settings[api.NoteSubscription] {
		t.Fatalf("dry run: %+v %v", out, err)
	}
	if !s.Notifications(0).Settings[api.NoteSubscription] {
		t.Fatal("dry run changed the setting")
	}
	if _, err := s.SetNotifications(api.NotificationSettings{Settings: map[string]bool{"weather": true}}); err == nil {
		t.Fatal("unknown category accepted")
	}
	if _, err := s.SetNotifications(api.NotificationSettings{Settings: map[string]bool{api.NoteSubscription: false}}); err != nil {
		t.Fatal(err)
	}
	emit("third")
	if len(s.Notifications(0).Recent) != 2 {
		t.Fatal("notified with the category off")
	}
	// The switches survive a restart (state.json).
	s2, err := New(Config{Home: s.home, Core: fakeCore{on: new(bool)}, SystemProxy: nopProxy{}})
	if err != nil {
		t.Fatal(err)
	}
	if s2.Notifications(0).Settings[api.NoteSubscription] {
		t.Fatal("switch lost on restart")
	}
}
