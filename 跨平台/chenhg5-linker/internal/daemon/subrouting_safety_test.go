package daemon

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/profile"
)

// refuseCore refuses a configuration holding word, as the core refuses an
// option it does not take.
type refuseCore struct {
	fakeCore
	word   string
	checks *atomic.Int32 // counted when set
}

func (c refuseCore) Check(cfg []byte) error {
	if c.checks != nil {
		c.checks.Add(1)
	}
	if bytes.Contains(cfg, []byte(c.word)) {
		return errors.New("refused " + c.word)
	}
	return nil
}

func newRefusingService(t *testing.T, word string, checks ...*atomic.Int32) *Service {
	t.Helper()
	home := t.TempDir()
	if err := os.WriteFile(filepath.Join(home, "profile.yaml"), []byte(groupProfile), 0o600); err != nil {
		t.Fatal(err)
	}
	off := false
	c := refuseCore{fakeCore: fakeCore{on: &off}, word: word}
	if len(checks) > 0 {
		c.checks = checks[0]
	}
	s, err := New(Config{Home: home, Core: c, SystemProxy: nopProxy{}})
	if err != nil {
		t.Fatal(err)
	}
	return s
}

// servedConfig serves a config the test can change.
func servedConfig(t *testing.T, body string) (*httptest.Server, *atomic.Value) {
	var v atomic.Value
	v.Store(body)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.Write([]byte(v.Load().(string))) }))
	t.Cleanup(srv.Close)
	return srv, &v
}

func addRouted(t *testing.T, s *Service, name, url string) {
	t.Helper()
	var add api.SubscriptionAdd
	add.Name, add.URL, add.Update, add.RulesAndGroups = name, url, true, true
	if _, err := s.AddSubscription(context.Background(), add); err != nil {
		t.Fatal(err)
	}
}

// A subscription's rules and groups the core refuses are left out, alone:
// the profile keeps building, changes still apply, the other
// subscriptions' stay, and the module says why. They come back with an
// update the core takes.
func TestSubscriptionRoutingCoreRefusal(t *testing.T) {
	const bad = `
proxies:
  - {name: HK 1, type: ss, server: 10.1.0.1, port: 1, cipher: aes-128-gcm, password: p}
proxy-groups:
  - {name: Refused, type: select, proxies: [HK 1]}
rules:
  - DOMAIN,bad.example,Refused
`
	const good = `
proxies:
  - {name: US 1, type: ss, server: 10.1.0.2, port: 1, cipher: aes-128-gcm, password: p}
proxy-groups:
  - {name: Music, type: select, proxies: [US 1]}
rules:
  - DOMAIN,music.example,Music
`
	var checks atomic.Int32
	s := newRefusingService(t, `"Refused"`, &checks)
	badSrv, badBody := servedConfig(t, bad)
	goodSrv, _ := servedConfig(t, good)
	addRouted(t, s, "air", badSrv.URL+"/sub")
	addRouted(t, s, "sea", goodSrv.URL+"/sub")

	if _, ok := layeredGroup(s, "Refused"); ok {
		t.Fatal("refused group laid over")
	}
	if _, ok := layeredGroup(s, "Music"); !ok {
		t.Fatal("the other subscription's group is gone")
	}
	m, _ := subModule(t, s, "air")
	if !strings.Contains(m.LastError, "refused") {
		t.Fatalf("module %+v", m)
	}
	// While it stays refused a change costs a check per build, not a
	// round of them: the refused content is left out first.
	before := checks.Load()
	if _, err := s.SetGroup(api.GroupSet{Group: profile.Group{Name: "Two", Type: profile.GroupSelect, Proxies: []string{"hk"}}}); err != nil {
		t.Fatalf("a change after the refusal: %v", err)
	}
	if n := checks.Load() - before; n > 2 {
		t.Errorf("a change took %d core checks", n)
	}
	if _, ok := layeredGroup(s, "Refused"); ok {
		t.Fatal("refused group laid over after a change")
	}
	if _, err := s.UpdateSubscriptions(context.Background(), nil); err != nil {
		t.Fatalf("update: %v", err)
	}

	badBody.Store(strings.ReplaceAll(bad, "Refused", "Fine"))
	if _, err := s.UpdateSubscriptions(context.Background(), nil); err != nil {
		t.Fatal(err)
	}
	if _, ok := layeredGroup(s, "Fine"); !ok {
		t.Fatal("the update the core takes did not come back")
	}
	if m, _ := subModule(t, s, "air"); m.LastError != "" {
		t.Fatalf("module %+v", m)
	}
}

// A dry run, and a download without rules and groups, leave the module as
// the person set it: off, its policy, its place.
func TestSubscriptionModuleKeptByTrials(t *testing.T) {
	s := newGroupService(t)
	srv, body := servedConfig(t, providerV1)
	addRouted(t, s, "air", srv.URL+"/sub")
	m, _ := subModule(t, s, "air")
	if _, err := s.SetModuleEnabled(api.ModuleRef{Name: m.Name}, false); err != nil {
		t.Fatal(err)
	}
	if _, err := s.SetModule(api.ModuleSet{Name: m.Name, Via: "Proxy"}); err != nil {
		t.Fatal(err)
	}
	state := func() moduleMeta {
		s.mu.Lock()
		defer s.mu.Unlock()
		i := slices.IndexFunc(s.st.Modules, func(x moduleMeta) bool { return x.Sub == "air" })
		if i < 0 {
			t.Fatal("module gone")
		}
		return s.st.Modules[i]
	}
	check := func(when string) {
		t.Helper()
		if got := state(); got.Enabled || got.Via != "Proxy" {
			t.Fatalf("%s: module %+v", when, got)
		}
		// What is saved too: a restart finds it as left.
		saved, err := os.ReadFile(filepath.Join(s.home, "state.json"))
		if err != nil || !regexp.MustCompile(`"subscription": ?"air"`).Match(saved) {
			t.Fatalf("%s: state.json lost the module: %v", when, err)
		}
	}

	off := false
	if _, err := s.SetSubscription(api.SubscriptionSet{Name: "air", RulesAndGroups: &off, DryRun: true}); err != nil {
		t.Fatal(err)
	}
	check("dry run")

	body.Store("ss://YWVzLTEyOC1nY206cA@10.1.0.1:1#HK%201\n")
	if _, err := s.UpdateSubscriptions(context.Background(), nil); err != nil {
		t.Fatal(err)
	}
	check("download without rules and groups")
	body.Store(providerV1)
	if _, err := s.UpdateSubscriptions(context.Background(), nil); err != nil {
		t.Fatal(err)
	}
	check("back")
}

// Two subscriptions with a group of one name: the second's has a name of
// its own that stays, so removing or editing it sticks; two with a rule
// list of one name but other addresses do not share it.
func TestSubscriptionRoutingTwoSubscriptions(t *testing.T) {
	const other = `
proxies:
  - {name: JP 1, type: ss, server: 10.2.0.1, port: 1, cipher: aes-128-gcm, password: p}
proxy-groups:
  - {name: Auto, type: url-test, proxies: [JP 1]}
  - {name: Pick, type: select, proxies: [Auto, JP 1]}
rule-providers:
  ads: {type: http, behavior: domain, url: "https://other.example.com/ads.txt"}
rules:
  - RULE-SET,ads,REJECT
  - DOMAIN,jp.example,Auto
`
	s := newGroupService(t)
	a, _ := servedConfig(t, providerV1)
	b, _ := servedConfig(t, other)
	addRouted(t, s, "air", a.URL+"/sub")
	addRouted(t, s, "sea", b.URL+"/sub")

	if _, ok := layeredGroup(s, "Auto (sea)"); !ok {
		t.Fatal("no Auto (sea)")
	}
	if g, _ := layeredGroup(s, "Pick"); !slices.Equal(g.Proxies[:1], []string{"Auto (sea)"}) {
		t.Fatalf("Pick %+v", g)
	}
	rules := layeredRules(s)
	if !slices.Contains(rules, "DOMAIN,jp.example,Auto (sea)") || slices.Contains(rules, "RULE-SET,ads,REJECT") && strings.Count(strings.Join(rules, "\n"), "RULE-SET,ads,REJECT") > 1 {
		t.Fatalf("rules %q", rules)
	}
	m, _ := subModule(t, s, "sea")
	if !slices.ContainsFunc(m.Skipped, func(sk profile.ModuleSkip) bool { return sk.Code == "rule_set_taken_sub" && sk.Key == "ads" }) {
		t.Fatalf("sea skipped %+v", m.Skipped)
	}

	// Names do not follow the modules' state or order: air's off, then
	// sea's first, and sea's group is still "Auto (sea)" (a pick or rule
	// naming "Auto" never lands on sea's).
	airMod, _ := subModule(t, s, "air")
	seaMod, _ := subModule(t, s, "sea")
	if _, err := s.SetModuleEnabled(api.ModuleRef{Name: airMod.Name}, false); err != nil {
		t.Fatal(err)
	}
	if _, ok := layeredGroup(s, "Auto (sea)"); !ok {
		t.Fatal("air off: sea's Auto was renamed")
	}
	if _, ok := layeredGroup(s, "Auto"); ok {
		t.Fatal("air off: there is a plain Auto")
	}
	zero := 0
	if _, err := s.SetModule(api.ModuleSet{Name: seaMod.Name, Position: &zero}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.SetModuleEnabled(api.ModuleRef{Name: airMod.Name}, true); err != nil {
		t.Fatal(err)
	}
	if _, ok := layeredGroup(s, "Auto (sea)"); !ok {
		t.Fatal("sea first: sea's Auto was renamed")
	}
	if g, ok := layeredGroup(s, "Auto"); !ok || g.Type != profile.GroupURLTest || !slices.Contains(g.Proxies, "HK 1") {
		t.Fatalf("sea first: air's Auto is %+v, %v", g, ok)
	}

	// Edit it: the person's copy keeps the name and takes its place.
	g, _ := layeredGroup(s, "Auto (sea)")
	g.Type = profile.GroupSelect
	if _, err := s.SetGroup(api.GroupSet{Group: g}); err != nil {
		t.Fatal(err)
	}
	if _, ok := layeredGroup(s, "Auto (sea) 2"); ok {
		t.Fatal("the edited copy pushed the subscription's group to another name")
	}
	if !slices.Contains(layeredRules(s), "DOMAIN,jp.example,Auto (sea)") {
		t.Fatalf("rules %q", layeredRules(s))
	}
	// Remove the copy, then the subscription's group: it stays out.
	if _, err := s.RemoveGroup(api.GroupRemove{Name: "Auto (sea)"}); err != nil {
		t.Fatal(err)
	}
	if _, ok := layeredGroup(s, "Auto (sea)"); !ok {
		t.Fatal("removing the copy did not bring the subscription's back")
	}
	if _, err := s.RemoveGroup(api.GroupRemove{Name: "Auto (sea)"}); err != nil {
		t.Fatal(err)
	}
	if _, ok := layeredGroup(s, "Auto (sea)"); ok {
		t.Fatal("removed group came back")
	}
}
