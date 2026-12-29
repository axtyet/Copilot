package daemon

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/profile"
)

// The provider's config, before and after it changes.
const (
	providerV1 = `
proxies:
  - {name: HK 1, type: ss, server: 10.1.0.1, port: 1, cipher: aes-128-gcm, password: p}
  - {name: US 1, type: ss, server: 10.1.0.2, port: 1, cipher: aes-128-gcm, password: p}
proxy-groups:
  - {name: Proxy, type: select, proxies: [HK 1, US 1]}
  - {name: Streaming, type: select, proxies: [US 1, HK 1]}
  - {name: Auto, type: url-test, proxies: [HK 1, US 1]}
  - {name: Games, type: select, proxies: [HK 1]}
rule-providers:
  ads: {type: http, behavior: domain, url: "https://lists.example.com/ads.txt"}
rules:
  - RULE-SET,ads,REJECT
  - DOMAIN-SUFFIX,netflix.com,Streaming
  - DOMAIN,auto.example,Auto
  - DOMAIN,games.example,Games
  - DOMAIN,proxy.example,Proxy
  - MATCH,Auto
`
	providerV2 = `
proxies:
  - {name: HK 1, type: ss, server: 10.1.0.1, port: 1, cipher: aes-128-gcm, password: p}
  - {name: US 1, type: ss, server: 10.1.0.2, port: 1, cipher: aes-128-gcm, password: p}
proxy-groups:
  - {name: Streaming, type: select, proxies: [HK 1]}
  - {name: Games, type: select, proxies: [US 1]}
  - {name: Music, type: select, proxies: [US 1, HK 1]}
rules:
  - DOMAIN-SUFFIX,netflix.com,Streaming
  - DOMAIN-SUFFIX,spotify.com,Music
  - DOMAIN,games.example,Games
`
)

func layeredGroup(s *Service, name string) (profile.Group, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	p := s.layered()
	i := slices.IndexFunc(p.Groups, func(g profile.Group) bool { return g.Name == name })
	if i < 0 {
		return profile.Group{}, false
	}
	return p.Groups[i], true
}

func layeredRules(s *Service) []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.layered().Rules
}

func subModule(t *testing.T, s *Service, sub string) (api.ModuleInfo, bool) {
	t.Helper()
	for _, m := range s.Modules(false).Modules {
		if m.Subscription == sub {
			return m, true
		}
	}
	return api.ModuleInfo{}, false
}

func TestSubscriptionRulesAndGroups(t *testing.T) {
	var version atomic.Value
	version.Store(providerV1)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte(version.Load().(string)))
	}))
	defer srv.Close()
	s := newGroupService(t) // the person's group Proxy [hk, jp]
	ctx := context.Background()
	var add api.SubscriptionAdd
	add.Name, add.URL, add.Update, add.RulesAndGroups = "air", srv.URL+"/sub", true, true
	if _, err := s.AddSubscription(ctx, add); err != nil {
		t.Fatal(err)
	}

	// A module of the list, before the person's rules, with what was
	// not taken.
	m, ok := subModule(t, s, "air")
	if !ok || !m.Enabled || m.Source != api.ModuleSourceSubscription {
		t.Fatalf("module %+v", m)
	}
	codes := map[string]bool{}
	for _, sk := range m.Skipped {
		codes[sk.Code+":"+sk.Key] = true
	}
	if !codes["final:"] || !codes["group_name_taken:Proxy"] {
		t.Fatalf("skipped %v", codes)
	}
	rules := layeredRules(s)
	for _, want := range []string{"RULE-SET,ads,REJECT", "DOMAIN-SUFFIX,netflix.com,Streaming", "DOMAIN,auto.example,Auto", "DOMAIN,proxy.example,Proxy"} {
		if !slices.Contains(rules, want) {
			t.Fatalf("rules %q lack %q", rules, want)
		}
	}
	if i, j := slices.Index(rules, "DOMAIN,proxy.example,Proxy"), slices.Index(rules, "MATCH,Proxy"); i < 0 || j < i {
		t.Fatalf("subscription rules after the person's: %q", rules)
	}
	if g, ok := layeredGroup(s, "Streaming"); !ok || !slices.Equal(g.Proxies, []string{"US 1", "HK 1"}) {
		t.Fatalf("Streaming %+v", g)
	}
	if g, _ := layeredGroup(s, "Proxy"); !slices.Equal(g.Proxies, []string{"hk", "jp"}) {
		t.Fatalf("the person's Proxy changed: %+v", g)
	}
	s.mu.Lock()
	sets := s.downloadSets(s.prof)
	targets := s.ruleSetTargets(s.prof)
	s.mu.Unlock()
	if !slices.ContainsFunc(sets, func(rs profile.RuleSet) bool { return rs.Name == "ads" }) {
		t.Fatalf("ads not downloaded: %+v", sets)
	}
	// It is fetched as a provider's list: only from public addresses.
	if !slices.ContainsFunc(targets, func(t ruleSetTarget) bool { return t.key == "ads" && t.provider }) {
		t.Fatalf("ads is not a provider's list: %+v", targets)
	}
	// Nothing of it is written into the profile.
	b, _ := os.ReadFile(filepath.Join(s.home, "profile.yaml"))
	if strings.Contains(string(b), "Streaming") || strings.Contains(string(b), "netflix") {
		t.Fatalf("profile.yaml holds the subscription's routing:\n%s", b)
	}

	// Its groups are listed, marked, and can be chosen.
	gs, err := s.Groups()
	if err != nil {
		t.Fatal(err)
	}
	marked := false
	for _, g := range gs {
		marked = marked || g.Name == "Streaming" && g.Subscription == "air"
		if g.Name == "Proxy" && g.Subscription != "" {
			t.Fatalf("the person's group marked: %+v", g)
		}
	}
	if !marked {
		t.Fatalf("groups %+v", gs)
	}
	if _, err := s.Select(api.SelectRequest{Group: "Streaming", Member: "HK 1"}); err != nil {
		t.Fatal(err)
	}

	// An update brings the new groups and rules; the choice stays.
	version.Store(providerV2)
	if _, err := s.UpdateSubscriptions(ctx, []string{"air"}); err != nil {
		t.Fatal(err)
	}
	if _, ok := layeredGroup(s, "Auto"); ok {
		t.Fatal("a group the provider dropped stays")
	}
	if g, ok := layeredGroup(s, "Music"); !ok || len(g.Proxies) != 2 {
		t.Fatalf("Music %+v", g)
	}
	rules = layeredRules(s)
	if slices.Contains(rules, "DOMAIN,auto.example,Auto") || !slices.Contains(rules, "DOMAIN-SUFFIX,spotify.com,Music") {
		t.Fatalf("rules after the update %q", rules)
	}
	if s.st.Selected["Streaming"] != "HK 1" {
		t.Fatalf("choice %q", s.st.Selected["Streaming"])
	}

	// Editing a group of it keeps the person's copy, which updates leave.
	mine := profile.Group{Name: "Streaming", Type: profile.GroupSelect, Proxies: []string{"US 1"}}
	if _, err := s.SetGroup(api.GroupSet{Group: mine}); err != nil {
		t.Fatal(err)
	}
	version.Store(providerV1)
	if _, err := s.UpdateSubscriptions(ctx, []string{"air"}); err != nil {
		t.Fatal(err)
	}
	if g, _ := layeredGroup(s, "Streaming"); !slices.Equal(g.Proxies, []string{"US 1"}) {
		t.Fatalf("detached copy overwritten: %+v", g)
	}
	if cfg := s.GroupConfig(); cfg.Detached["Streaming"] != "air" {
		t.Fatalf("detached %v", cfg.Detached)
	}
	// Removing the copy brings the subscription's back.
	if _, err := s.RemoveGroup(api.GroupRemove{Name: "Streaming"}); err != nil {
		t.Fatal(err)
	}
	if g, _ := layeredGroup(s, "Streaming"); !slices.Equal(g.Proxies, []string{"US 1", "HK 1"}) {
		t.Fatalf("Streaming after re-attaching: %+v", g)
	}

	// Removing a group of it leaves it out from now on; its rules go to
	// the module's Via.
	if _, err := s.RemoveGroup(api.GroupRemove{Name: "Games"}); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(s.prof.Subscriptions[0].SkipGroups, []string{"Games"}) {
		t.Fatalf("skip_groups %v", s.prof.Subscriptions[0].SkipGroups)
	}
	if _, ok := layeredGroup(s, "Games"); ok {
		t.Fatal("removed group came back")
	}
	if !slices.ContainsFunc(layeredRules(s), func(l string) bool {
		return strings.HasPrefix(l, "DOMAIN,games.example,") && !strings.HasSuffix(l, ",Games")
	}) {
		t.Fatalf("rules %q", layeredRules(s))
	}
	restore := []string{}
	if _, err := s.SetSubscription(api.SubscriptionSet{Name: "air", SkipGroups: &restore}); err != nil {
		t.Fatal(err)
	}
	if _, ok := layeredGroup(s, "Games"); !ok {
		t.Fatal("restored group missing")
	}

	// The module is turned off, moved, but not removed on its own.
	if _, err := s.RemoveModule(api.ModuleRef{Name: m.Name}); err == nil {
		t.Fatal("subscription module removed on its own")
	}
	if _, err := s.SetModuleEnabled(api.ModuleRef{Name: m.Name}, false); err != nil {
		t.Fatal(err)
	}
	if _, ok := layeredGroup(s, "Streaming"); ok {
		t.Fatal("module off, groups still there")
	}
	if _, err := s.SetModuleEnabled(api.ModuleRef{Name: m.Name}, true); err != nil {
		t.Fatal(err)
	}

	// Renaming the subscription keeps the module's place and switch.
	n := "sky"
	if _, err := s.SetSubscription(api.SubscriptionSet{Name: "air", NewName: &n}); err != nil {
		t.Fatal(err)
	}
	if m2, ok := subModule(t, s, "sky"); !ok || !m2.Enabled || m2.Name != m.Name {
		t.Fatalf("after renaming: %+v", m2)
	}
	if _, ok := layeredGroup(s, "Streaming"); !ok {
		t.Fatal("groups lost with the rename")
	}

	// Turned off on the subscription: the module and its groups go.
	off := false
	if _, err := s.SetSubscription(api.SubscriptionSet{Name: "sky", RulesAndGroups: &off}); err != nil {
		t.Fatal(err)
	}
	if _, ok := subModule(t, s, "sky"); ok {
		t.Fatal("module stays")
	}
	if _, ok := layeredGroup(s, "Streaming"); ok {
		t.Fatal("groups stay")
	}
}

// Without rules_and_groups, a Clash subscription's routing is kept (to
// turn on later without a download) but not used.
func TestSubscriptionRoutingOff(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.Write([]byte(providerV1)) }))
	defer srv.Close()
	s := newGroupService(t)
	var add api.SubscriptionAdd
	add.Name, add.URL, add.Update = "air", srv.URL+"/sub", true
	if _, err := s.AddSubscription(context.Background(), add); err != nil {
		t.Fatal(err)
	}
	if _, ok := subModule(t, s, "air"); ok {
		t.Fatal("module without rules_and_groups")
	}
	if _, ok := layeredGroup(s, "Streaming"); ok {
		t.Fatal("groups without rules_and_groups")
	}
	subs := s.Subscriptions(false)
	if len(subs) != 1 || !subs[0].Routing || subs[0].RoutingGroups != 4 || subs[0].RoutingRules != 6 {
		t.Fatalf("info %+v", subs)
	}
	on := true
	if _, err := s.SetSubscription(api.SubscriptionSet{Name: "air", RulesAndGroups: &on}); err != nil {
		t.Fatal(err)
	}
	if _, ok := layeredGroup(s, "Streaming"); !ok {
		t.Fatal("turned on: no groups")
	}
}

// Chained lines and a subscription's groups together: a chain can enter
// by a subscription's group and exit by its line, and the person's copy
// of a subscription's group can use a chained line.
func TestSubscriptionGroupsAndChains(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte(providerV1))
	}))
	defer srv.Close()
	s := newGroupService(t)
	ctx := context.Background()
	var add api.SubscriptionAdd
	add.Name, add.URL, add.Update, add.RulesAndGroups = "air", srv.URL+"/sub", true, true
	if _, err := s.AddSubscription(ctx, add); err != nil {
		t.Fatal(err)
	}
	// Exit by the subscription's line, enter by its group.
	if _, err := s.SetChain(api.ChainSet{Name: "JP then US", Entry: "jp", Exit: "US 1"}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.SetChain(api.ChainSet{Name: "Stream then HK", Entry: "Streaming", Exit: "hk"}); err != nil {
		t.Fatal(err)
	}
	// The person's copy of Streaming uses a chained line.
	mine := profile.Group{Name: "Streaming", Type: profile.GroupSelect, Proxies: []string{"US 1", "JP then US"}}
	if _, err := s.SetGroup(api.GroupSet{Group: mine}); err != nil {
		t.Fatal(err)
	}
	s.mu.Lock()
	r, err := s.resolve(s.layered())
	s.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range r.ChainStates {
		if c.Missing != "" {
			t.Errorf("chain %s misses %s", c.Line, c.Missing)
		}
	}
	if r.Chains["Stream then HK"] != "Streaming" || r.Chains["JP then US"] != "jp" {
		t.Fatalf("chains %v", r.Chains)
	}
	if len(r.Gone) != 0 {
		t.Fatalf("gone %+v", r.Gone)
	}
	if g, _ := layeredGroup(s, "Streaming"); !slices.Equal(g.Proxies, []string{"US 1", "JP then US"}) {
		t.Fatalf("Streaming %+v", g)
	}
	// The subscription's rule for netflix still goes to Streaming.
	if !slices.Contains(layeredRules(s), "DOMAIN-SUFFIX,netflix.com,Streaming") {
		t.Fatalf("rules %q", layeredRules(s))
	}
	// A chain named like a subscription's group: the person's name wins,
	// as with the person's groups (Proxy).
	if _, err := s.SetChain(api.ChainSet{Name: "Games", Entry: "jp", Exit: "hk"}); err != nil {
		t.Fatal(err)
	}
	m, _ := subModule(t, s, "air")
	if !slices.ContainsFunc(m.Skipped, func(sk profile.ModuleSkip) bool { return sk.Code == "group_name_taken" && sk.Key == "Games" }) {
		t.Fatalf("skipped %+v", m.Skipped)
	}
	if _, ok := layeredGroup(s, "Games"); ok {
		t.Fatal("the subscription's Games is still a group")
	}
	if !slices.Contains(layeredRules(s), "DOMAIN,games.example,Games") {
		t.Fatalf("rules %q", layeredRules(s))
	}
	s.mu.Lock()
	r, err = s.resolve(s.layered())
	s.mu.Unlock()
	if err != nil || r.Chains["Games"] != "jp" {
		t.Fatalf("chain Games: %v %v", r.Chains, err)
	}
}
