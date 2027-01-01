package daemon

import (
	"encoding/json"
	"maps"
	"os"
	"path/filepath"
	"runtime"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/profile"
)

const pickProfile = `mode: rule
listen: 127.0.0.1:27995
proxies:
  - {name: hk, type: socks, server: 10.0.0.1, port: 1080}
  - {name: jp, type: socks, server: 10.0.0.2, port: 1080}
groups:
  - {name: Proxy, type: select, proxies: [GroupA, hk, jp]}
  - {name: GroupA, type: select, proxies: [hk, jp]}
  - {name: GroupB, type: select, proxies: [hk, jp]}
rules:
  - MATCH,Proxy
`

// pickCore is a core that keeps its groups and picks, as a real one does,
// until it is started again.
type pickCore struct {
	fakeCore
	live *[]core.GroupState
	next func() []core.GroupState // the groups of the next start
}

func (c pickCore) Groups() ([]core.GroupState, error) { return *c.live, nil }

func (c pickCore) Start(b []byte) error {
	*c.live = c.next()
	return c.fakeCore.Start(b)
}

func (c pickCore) Select(group, member string) error {
	for i, g := range *c.live {
		if g.Name == group {
			(*c.live)[i].Selected = member
		}
	}
	return nil
}

// newPickService is a service with prof, whose state holds selected.
func newPickService(t *testing.T, prof, state string, running bool) (*Service, *[]core.GroupState) {
	t.Helper()
	home := t.TempDir()
	for name, text := range map[string]string{"profile.yaml": prof, "state.json": state} {
		if err := os.WriteFile(filepath.Join(home, name), []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	on, live := false, []core.GroupState{}
	var s *Service
	c := pickCore{fakeCore: fakeCore{on: &on}, live: &live, next: func() []core.GroupState {
		var out []core.GroupState
		for _, g := range s.prof.Groups {
			gs := core.GroupState{Name: g.Name, Type: g.Type, Members: g.Proxies, Selected: s.wantSel[g.Name]}
			if gs.Selected == "" {
				gs.Selected = g.Proxies[0]
			}
			out = append(out, gs)
		}
		return out
	}}
	s, err := New(Config{Home: home, Core: c, SystemProxy: nopProxy{}})
	if err != nil {
		t.Fatal(err)
	}
	if running {
		if _, err := s.Start(api.StartRequest{}); err != nil {
			t.Fatal(err)
		}
	}
	return s, &live
}

// savedPicks reads the choices back from state.json.
func savedPicks(t *testing.T, s *Service) map[string]string {
	t.Helper()
	b, err := os.ReadFile(s.statePath())
	if err != nil {
		t.Fatal(err)
	}
	var st struct{ Selected map[string]string }
	if err := json.Unmarshal(b, &st); err != nil {
		t.Fatal(err)
	}
	if fi, err := os.Stat(s.statePath()); err != nil || runtime.GOOS != "windows" && fi.Mode().Perm() != 0o600 {
		t.Fatalf("state.json: %v %v", fi.Mode(), err)
	}
	return st.Selected
}

func wantPicks(t *testing.T, s *Service, want map[string]string) {
	t.Helper()
	if got := savedPicks(t, s); !maps.Equal(got, want) {
		t.Fatalf("saved choices %v, want %v", got, want)
	}
}

const pickState = `{"selected": {"Proxy": "jp", "GroupA": "jp", "GroupB": "jp"}}`

// Choices go with their group (#639), also with a running core, which
// still has the group when its picks are captured.
func TestRemovedGroupsLeaveNoChoice(t *testing.T) {
	for name, running := range map[string]bool{"stopped": false, "running": true} {
		t.Run(name, func(t *testing.T) {
			s, _ := newPickService(t, pickProfile, pickState, running)
			if _, err := s.RemoveGroup(api.GroupRemove{Name: "GroupB", DryRun: true}); err != nil {
				t.Fatal(err)
			}
			wantPicks(t, s, map[string]string{"Proxy": "jp", "GroupA": "jp", "GroupB": "jp"})
			if _, err := s.RemoveGroup(api.GroupRemove{Name: "GroupB"}); err != nil {
				t.Fatal(err)
			}
			wantPicks(t, s, map[string]string{"Proxy": "jp", "GroupA": "jp"})

			// The whole profile replaced.
			p := s.prof.Clone()
			p.Groups = []profile.Group{{Name: "Proxy", Type: profile.GroupSelect, Proxies: []string{"hk", "jp"}}}
			b, err := p.Marshal()
			if err != nil {
				t.Fatal(err)
			}
			if _, err := s.PutProfile(api.Profile{YAML: string(b)}); err != nil {
				t.Fatal(err)
			}
			wantPicks(t, s, map[string]string{"Proxy": "jp"})
		})
	}
}

// A renamed group keeps its choice, and stays chosen in the group that
// holds it, live too.
func TestRenamedGroupKeepsItsChoice(t *testing.T) {
	for name, running := range map[string]bool{"stopped": false, "running": true} {
		t.Run(name, func(t *testing.T) {
			s, live := newPickService(t, pickProfile, `{"selected": {"Proxy": "GroupA", "GroupA": "jp", "GroupB": "jp"}}`, running)
			g := profile.Group{Name: "GroupC", Type: profile.GroupSelect, Proxies: []string{"hk", "jp"}}
			if _, err := s.SetGroup(api.GroupSet{Group: g, OldName: "GroupB"}); err != nil {
				t.Fatal(err)
			}
			wantPicks(t, s, map[string]string{"Proxy": "GroupA", "GroupA": "jp", "GroupC": "jp"})
			if running && (*live)[2].Selected != "jp" {
				t.Fatalf("live %+v", *live)
			}
			g.Name = "GroupD"
			if _, err := s.SetGroup(api.GroupSet{Group: g, OldName: "GroupA"}); err != nil {
				t.Fatal(err)
			}
			wantPicks(t, s, map[string]string{"Proxy": "GroupD", "GroupD": "jp", "GroupC": "jp"})
			if running && ((*live)[0].Selected != "GroupD" || (*live)[1].Selected != "jp") {
				t.Fatalf("live %+v", *live)
			}
		})
	}
}

// Choices left behind by earlier versions go when Linker starts; one whose
// line is missing stays.
func TestStartDropsChoicesOfMissingGroups(t *testing.T) {
	const state = `{"selected": {"Proxy": "gone line", "Old": "GroupA", "Ads": "hk"}}`
	s, _ := newPickService(t, pickProfile, state, false)
	if got := s.st.Selected; !maps.Equal(got, map[string]string{"Proxy": "gone line"}) {
		t.Fatalf("choices %v", got)
	}
	wantPicks(t, s, map[string]string{"Proxy": "gone line"})
	if _, err := s.RemoveGroup(api.GroupRemove{Name: "GroupB"}); err != nil {
		t.Fatal(err)
	}
	wantPicks(t, s, map[string]string{"Proxy": "gone line"})

	// The group of an override that is off keeps its choice.
	s, _ = newPickService(t, pickProfile+`overrides:
  - name: ads
    enabled: false
    groups:
      append:
        - {name: Ads, type: select, proxies: [hk, jp]}
`, state, false)
	if got := s.st.Selected; got["Ads"] != "hk" || got["Old"] != "" {
		t.Fatalf("choices %v", got)
	}

	// While a subscription brings groups, an unknown one may be its.
	s, _ = newPickService(t, pickProfile, `{"selected": {"Proxy": "hk", "Music": "jp", "GroupB": "jp"}, "modules": [{"name": "air", "subscription": "air", "enabled": false}]}`, false)
	if s.st.Selected["Music"] != "jp" {
		t.Fatalf("choices %v", s.st.Selected)
	}
}

// A subscription's group that is out for now (its rules turned off) keeps its choice; one of the profile's does not.
func TestSubscriptionGroupKeepsItsChoice(t *testing.T) {
	s := newGroupService(t)
	srv, _ := servedConfig(t, `
proxies:
  - {name: US 1, type: ss, server: 10.1.0.2, port: 1, cipher: aes-128-gcm, password: p}
  - {name: US 2, type: ss, server: 10.1.0.3, port: 1, cipher: aes-128-gcm, password: p}
proxy-groups:
  - {name: Music, type: select, proxies: [US 1, US 2]}
rules:
  - DOMAIN,music.example,Music
`)
	addRouted(t, s, "sea", srv.URL+"/sub")
	if _, err := s.SetGroup(api.GroupSet{Group: profile.Group{Name: "Mine", Type: profile.GroupSelect, Proxies: []string{"hk", "jp"}}}); err != nil {
		t.Fatal(err)
	}
	for g, m := range map[string]string{"Music": "US 2", "Mine": "jp"} {
		if _, err := s.Select(api.SelectRequest{Group: g, Member: m}); err != nil {
			t.Fatal(err)
		}
	}
	m, _ := subModule(t, s, "sea")
	s.mu.Lock()
	for i := range s.st.Modules {
		if s.st.Modules[i].Name == m.Name {
			s.st.Modules[i].Enabled = false
		}
	}
	s.mu.Unlock()
	if _, err := s.RemoveGroup(api.GroupRemove{Name: "Mine"}); err != nil {
		t.Fatal(err)
	}
	if got := savedPicks(t, s); got["Music"] != "US 2" || got["Mine"] != "" {
		t.Fatalf("choices %v", got)
	}
}
