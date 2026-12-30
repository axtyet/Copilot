package daemon

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/url"
	"slices"
	"strings"
	"sync"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/node"
	"github.com/chenhg5/linker/internal/profile"
)

// chainService has subscription Air (whose lines serve sets), a line of
// the profile's own (Home) and groups Proxy (all lines) and Entry.
func chainService(t *testing.T) (*Service, func(...string)) {
	t.Helper()
	var mu sync.Mutex
	lines := []string{"HK-1", "JP-1"}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		w.Write([]byte(providerYAML(lines...)))
	}))
	t.Cleanup(srv.Close)
	s, _ := newHistService(t)
	var req api.SubscriptionAdd
	req.Name, req.URL, req.Group, req.Update = "Air", srv.URL, "Proxy", true
	if _, err := s.AddSubscription(context.Background(), req); err != nil {
		t.Fatal(err)
	}
	cur := s.GetProfile(true)
	y := "proxies:\n" + strings.Replace(trojanLine("Home", 20443, "mine"), "sni: example.com", "tls: {enabled: true, sni: example.com}", 1) +
		subscriptionsBlock(t, cur.YAML) + `groups:
  - {name: Proxy, type: select, proxies: [Home], use: [Air]}
  - {name: Entry, type: select, proxies: [HK-1, Home]}
rules:
  - MATCH,Proxy
`
	if _, err := s.PutProfile(api.Profile{YAML: y, Revision: cur.Revision}); err != nil {
		t.Fatalf("%v\n%s", err, y)
	}
	serve := func(names ...string) {
		mu.Lock()
		lines = names
		mu.Unlock()
		if _, err := s.UpdateSubscriptions(context.Background(), []string{"Air"}); err != nil {
			t.Fatal(err)
		}
	}
	return s, serve
}

func chainsOf(t *testing.T, s *Service) map[string]api.Chain {
	t.Helper()
	l, err := s.Chains()
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]api.Chain{}
	for _, c := range l.Chains {
		out[c.Name] = c
	}
	return out
}

func TestChainedLinesService(t *testing.T) {
	s, serve := chainService(t)
	must := func(_ api.Change, err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	// Typos are refused, and dry runs change nothing.
	for _, req := range []api.ChainSet{{Entry: "Nope", Exit: "JP-1"}, {Entry: "Entry", Exit: "Nope"}, {Entry: "Home", Exit: "Proxy"}} {
		if _, err := s.SetChain(req); err == nil {
			t.Errorf("%+v accepted", req)
		}
	}
	must(s.SetChain(api.ChainSet{Entry: "Entry", Exit: "JP-1", DryRun: true}))
	if len(chainsOf(t, s)) != 0 {
		t.Fatal("dry run saved a chain")
	}
	must(s.SetChain(api.ChainSet{Entry: "Entry", Exit: "JP-1"}))
	must(s.SetChain(api.ChainSet{Name: "Far", Entry: "Entry → JP-1", Exit: "Home"}))
	if _, err := s.SetChain(api.ChainSet{Entry: "Entry", Exit: "JP-1"}); err == nil {
		t.Error("a second chain of the same name")
	}
	if _, err := s.SetChain(api.ChainSet{Old: "Far", Name: "Far", Entry: "Far", Exit: "Home"}); err == nil {
		t.Error("a chain through itself")
	}
	must(s.SetGroup(api.GroupSet{Group: profile.Group{Name: "Chains", Type: profile.GroupSelect, Proxies: []string{"Far", "Entry → JP-1"}}}))

	// Lines lists them as chains; they can't be shared as servers.
	nodes, err := s.Nodes(false)
	if err != nil {
		t.Fatal(err)
	}
	i := slices.IndexFunc(nodes.Nodes, func(n api.NodeInfo) bool { return n.Name == "Far" })
	if i < 0 || nodes.Nodes[i].Source != "chain" || nodes.Nodes[i].Chain == nil || nodes.Nodes[i].Chain.Exit != "Home" || nodes.Nodes[i].Via != "Entry → JP-1" {
		t.Fatalf("Far in the node list: %+v", nodes.Nodes)
	}
	if _, err := s.NodeShare("Far", false); err == nil || !strings.Contains(err.Error(), "chained line") {
		t.Errorf("share a chain: %v", err)
	}
	if res, err := s.NodesExport(api.NodesExport{Format: "clash"}, false); err != nil || strings.Contains(res.Content, "Far") {
		t.Errorf("export: %v", err)
	}

	// The group a chain enters by can't go while the chain uses it; a
	// renamed group is followed, and so is the unnamed chain's name.
	if _, err := s.RemoveGroup(api.GroupRemove{Name: "Entry"}); err == nil || !strings.Contains(strings.Join(err.(*api.Error).Details, ";"), "chain Entry → JP-1 (entry)") {
		t.Errorf("remove the entry group: %v", err)
	}
	must(s.SetGroup(api.GroupSet{OldName: "Entry", Group: profile.Group{Name: "In", Type: profile.GroupSelect, Proxies: []string{"HK-1", "Home"}}}))
	cs := chainsOf(t, s)
	if c := cs["In → JP-1"]; c.Entry != "In" || cs["Far"].Entry != "In → JP-1" {
		t.Fatalf("after renaming the entry group: %+v", cs)
	}
	if m := groupMembers(s, "Chains"); !slices.Contains(m, "In → JP-1") {
		t.Errorf("group lost the renamed chain: %v", m)
	}

	// A subscription update drops the exit: the profile still loads, the
	// chain (and the one through it) is unavailable; it's back with it.
	serve("HK-1")
	cs = chainsOf(t, s)
	if cs["In → JP-1"].Missing != "JP-1" || cs["Far"].Missing != "In → JP-1" {
		t.Fatalf("after JP-1 went: %+v", cs)
	}
	if _, err := s.resolve(s.prof); err != nil {
		t.Fatalf("the profile no longer resolves: %v", err)
	}
	serve("HK-1", "JP-1")
	if cs = chainsOf(t, s); cs["Far"].Missing != "" || cs["In → JP-1"].Missing != "" {
		t.Fatalf("after JP-1 came back: %+v", cs)
	}

	// Rename, then remove: refused while another chain enters by it;
	// groups that list it just lose it.
	must(s.SetChain(api.ChainSet{Old: "In → JP-1", Name: "Tokyo", Entry: "In", Exit: "JP-1"}))
	if cs = chainsOf(t, s); cs["Far"].Entry != "Tokyo" || !cs["Tokyo"].Named {
		t.Fatalf("after the rename: %+v", cs)
	}
	if _, err := s.RemoveChain(api.ChainRemove{Name: "Tokyo"}); err == nil {
		t.Error("removed a chain another one enters by")
	}
	must(s.RemoveChain(api.ChainRemove{Name: "Far"}))
	must(s.RemoveChain(api.ChainRemove{Name: "Tokyo"}))
	if m := groupMembers(s, "Chains"); len(m) != 0 || len(chainsOf(t, s)) != 0 {
		t.Errorf("after removing: group %v, chains %v", m, chainsOf(t, s))
	}
	if _, err := s.RemoveChain(api.ChainRemove{Name: "Tokyo"}); err == nil {
		t.Error("removed a chain that is not there")
	}
}

// A new chain joins the main group, so Home and the Lines page offer it
// (#602); not when its entry is that group (a loop), and changing a chain
// leaves the groups as they are.
func TestNewChainJoinsMainGroup(t *testing.T) {
	s, _ := chainService(t)
	ch, err := s.SetChain(api.ChainSet{Entry: "Entry", Exit: "JP-1", DryRun: true})
	if err != nil || ch.SummaryCode != api.SumChainAddedTo || slices.Contains(groupMembers(s, "Proxy"), "Entry → JP-1") {
		t.Fatalf("dry run: %v %+v %v", err, ch, groupMembers(s, "Proxy"))
	}
	ch, err = s.SetChain(api.ChainSet{Entry: "Entry", Exit: "JP-1"})
	if err != nil {
		t.Fatal(err)
	}
	if ch.SummaryCode != api.SumChainAddedTo || ch.SummaryArgs["group"] != "Proxy" || !strings.HasSuffix(ch.Summary, "in group Proxy") {
		t.Errorf("summary: %+v", ch)
	}
	if m := groupMembers(s, "Proxy"); !slices.Equal(m, []string{"Home", "Entry → JP-1"}) {
		t.Errorf("Proxy: %v", m)
	}
	if m := groupMembers(s, "Entry"); slices.Contains(m, "Entry → JP-1") {
		t.Errorf("another group took it: %v", m)
	}
	// Through the main group itself: in it, the chain would be a loop.
	ch, err = s.SetChain(api.ChainSet{Name: "Out", Entry: "Proxy", Exit: "Home"})
	if err != nil {
		t.Fatal(err)
	}
	if ch.SummaryCode != api.SumChainAdded || slices.Contains(groupMembers(s, "Proxy"), "Out") {
		t.Errorf("a chain through the main group: %+v %v", ch, groupMembers(s, "Proxy"))
	}
	// Taken out by hand, a change does not put it back.
	if _, err := s.SetGroup(api.GroupSet{Group: profile.Group{Name: "Proxy", Type: profile.GroupSelect, Proxies: []string{"Home"}, Use: []string{"Air"}}}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.SetChain(api.ChainSet{Old: "Entry → JP-1", Name: "Tokyo", Entry: "Entry", Exit: "JP-1"}); err != nil {
		t.Fatal(err)
	}
	if m := groupMembers(s, "Proxy"); slices.Contains(m, "Tokyo") {
		t.Errorf("a change put the chain back: %v", m)
	}
}

func groupMembers(s *Service, name string) []string {
	for _, g := range s.GroupConfig().Groups {
		if g.Name == name {
			return g.Proxies
		}
	}
	return nil
}

// Picks of chains follow their renames: a chain renamed by itself, and
// an unnamed chain renamed with the group it enters by.
func TestChainRenamesMovePicks(t *testing.T) {
	s, _ := chainService(t)
	must := func(_ api.Change, err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	must(s.SetChain(api.ChainSet{Entry: "Entry", Exit: "JP-1"}))
	must(s.SetGroup(api.GroupSet{Group: profile.Group{Name: "Pick", Type: profile.GroupSelect, Proxies: []string{"Home", "Entry → JP-1"}}}))
	must(s.Select(api.SelectRequest{Group: "Pick", Member: "Entry → JP-1"}))
	picked := func() string {
		s.mu.Lock()
		defer s.mu.Unlock()
		return s.st.Selected["Pick"]
	}
	must(s.SetGroup(api.GroupSet{OldName: "Entry", Group: profile.Group{Name: "In", Type: profile.GroupSelect, Proxies: []string{"HK-1", "Home"}}}))
	if got := picked(); got != "In → JP-1" {
		t.Fatalf("after renaming the entry group the pick is %q", got)
	}
	must(s.SetChain(api.ChainSet{Old: "In → JP-1", Name: "Tokyo", Entry: "In", Exit: "JP-1"}))
	if got := picked(); got != "Tokyo" {
		t.Fatalf("after renaming the chain the pick is %q", got)
	}
}

// Renames map each chain's hops once, from what they were.
func TestRenameChainHopsOnce(t *testing.T) {
	p := &profile.Profile{ChainedLines: []profile.Chain{
		{Entry: "JP 1", Exit: "US 1"},
		{Name: "Swap", Entry: "A", Exit: "B"},
		{Entry: "JP 1 → US 1", Exit: "B"}, // through the first, unnamed
	}}
	renamed := map[string]string{"JP 1": "JP 2", "JP 2": "JP 3", "A": "B", "B": "A"}
	renameChainHops(p, renamed)
	got := []string{}
	for _, c := range p.ChainedLines {
		got = append(got, c.Entry+"|"+c.Exit)
	}
	want := []string{"JP 2|US 1", "B|A", "JP 2 → US 1|A"}
	if !slices.Equal(got, want) {
		t.Fatalf("hops %q, want %q", got, want)
	}
	if renamed["JP 1 → US 1"] != "JP 2 → US 1" || renamed["JP 1 → US 1 → B"] != "JP 2 → US 1 → A" {
		t.Fatalf("renamed %v", renamed)
	}
}

// An unavailable chain can be renamed; one a sub-rule table names is in
// use; node list takes source chain.
func TestChainUnavailableAndRefs(t *testing.T) {
	s, serve := chainService(t)
	must := func(_ api.Change, err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	must(s.SetChain(api.ChainSet{Name: "Tok", Entry: "Entry", Exit: "JP-1"}))
	must(s.SetGroup(api.GroupSet{Group: profile.Group{Name: "Pick", Type: profile.GroupSelect, Proxies: []string{"Home", "Tok"}}}))
	serve("HK-1")
	must(s.SetChain(api.ChainSet{Old: "Tok", Name: "Tokyo", Entry: "Entry", Exit: "JP-1"}))
	if cs := chainsOf(t, s); cs["Tokyo"].Missing != "JP-1" {
		t.Fatalf("chains %+v", cs)
	}
	serve("HK-1", "JP-1")

	cur := s.GetProfile(true)
	y := strings.Replace(cur.YAML, "rules:\n", "sub_rules:\n  web:\n    - DOMAIN,a.example,Tokyo\nrules:\n", 1)
	if _, err := s.PutProfile(api.Profile{YAML: y, Revision: cur.Revision}); err != nil {
		t.Fatalf("%v\n%s", err, y)
	}
	_, err := s.RemoveChain(api.ChainRemove{Name: "Tokyo"})
	var e *api.Error
	if !errors.As(err, &e) || e.ReasonCode != api.ReasonChainInUse || len(e.Details) != 1 {
		t.Fatalf("remove a chain a sub-rule names: %v %q", err, e.Details)
	}

	list, err := s.Nodes(false)
	if err != nil {
		t.Fatal(err)
	}
	only, err := s.filterNodes(list, url.Values{"source": {"chain"}})
	if err != nil || len(only.Nodes) != 1 || only.Nodes[0].Name != "Tokyo" {
		t.Fatalf("source chain: %+v, %v", only, err)
	}
}

// A chain cannot take the name of a line or group there is now (it would
// take over what names it); a WireGuard exit is refused when written and
// unavailable when a subscription makes the exit WireGuard.
func TestChainNamesAndWireGuard(t *testing.T) {
	s, _ := chainService(t)
	_, err := s.SetChain(api.ChainSet{Name: "JP-1", Entry: "Home", Exit: "HK-1"})
	var e *api.Error
	if !errors.As(err, &e) || e.ReasonCode != api.ReasonChainExists || !strings.Contains(e.Message, "is a line") {
		t.Errorf("chain named like a subscription line: %v", err)
	}
	for _, name := range []string{"Home", "Proxy"} {
		if _, err := s.SetChain(api.ChainSet{Name: name, Entry: "Home", Exit: "HK-1"}); err == nil {
			t.Errorf("chain named %s accepted", name)
		}
	}
	// A group renamed so that an unnamed chain's name is a line's.
	if _, err := s.SetChain(api.ChainSet{Entry: "Entry", Exit: "HK-1"}); err != nil {
		t.Fatal(err)
	}
	if len(chainsOf(t, s)) != 1 {
		t.Fatal("chains")
	}

	cur := s.GetProfile(true)
	indent := cur.YAML[strings.Index(cur.YAML, "proxies:\n")+len("proxies:\n"):]
	indent = indent[:len(indent)-len(strings.TrimLeft(indent, " "))]
	y := strings.Replace(cur.YAML, "proxies:\n", "proxies:\n"+indent+"- {name: WG, type: wireguard, server: 10.0.0.9, port: 51820, wireguard: {private_key: \"aGVsbG9oZWxsb2hlbGxvaGVsbG9oZWxsb2hlbGxvaGU=\", local_address: [10.9.0.2/32], peers: [{public_key: \"aGVsbG9oZWxsb2hlbGxvaGVsbG9oZWxsb2hlbGxvaGU=\"}]}}\n", 1)
	if _, err := s.PutProfile(api.Profile{YAML: y, Revision: cur.Revision}); err != nil {
		t.Fatalf("%v\n%s", err, y)
	}
	if _, err := s.SetChain(api.ChainSet{Entry: "Home", Exit: "WG"}); err == nil || !strings.Contains(err.Error(), "WireGuard") {
		t.Errorf("WireGuard exit: %v", err)
	}
}

// A WireGuard exit a subscription brings later leaves the chain
// unavailable; the profile still loads and changes.
func TestChainExitTurnsWireGuard(t *testing.T) {
	s, _ := chainService(t)
	if _, err := s.SetChain(api.ChainSet{Name: "Tok", Entry: "Home", Exit: "JP-1"}); err != nil {
		t.Fatal(err)
	}
	s.mu.Lock()
	p := s.prof.Clone()
	s.mu.Unlock()
	r, err := p.ResolveWith(func(sub string) []node.Node {
		ns := slices.Clone(s.subNodes(sub))
		for i := range ns {
			if ns[i].Name == "JP-1" {
				ns[i].Type = node.TypeWireGuard
			}
		}
		return ns
	}, func(string) string { return "" })
	if err != nil {
		t.Fatalf("the profile no longer loads: %v", err)
	}
	if st := r.ChainStates[0]; st.Missing != "JP-1" || st.Why != profile.ChainWhyWireGuard {
		t.Fatalf("state %+v", st)
	}
}

// A loop through a line that is gone now loads (with a warning) but is
// not written.
func TestChainLoopThroughGoneRefused(t *testing.T) {
	s, serve := chainService(t)
	serve("HK-1")
	cur := s.GetProfile(true)
	y := strings.Replace(cur.YAML, "rules:\n", "chains:\n    - {name: A, entry: Loop, exit: JP-1}\nrules:\n", 1)
	y = strings.Replace(y, "groups:\n", "groups:\n    - {name: Loop, type: select, proxies: [A, Home]}\n", 1)
	_, err := s.PutProfile(api.Profile{YAML: y, Revision: cur.Revision})
	if err == nil || !strings.Contains(err.Error(), "cycle") {
		t.Fatalf("loop through a gone line written: %v\n%s", err, y)
	}
}

// A profile save cannot give a chain a line's name either.
func TestPutProfileChainNames(t *testing.T) {
	s, _ := chainService(t)
	cur := s.GetProfile(true)
	y := strings.Replace(cur.YAML, "rules:\n", "chains:\n    - {name: JP-1, entry: Home, exit: HK-1}\nrules:\n", 1)
	_, err := s.PutProfile(api.Profile{YAML: y, Revision: cur.Revision})
	var e *api.Error
	if !errors.As(err, &e) || e.ReasonCode != api.ReasonChainExists {
		t.Fatalf("save with a chain named like a line: %v", err)
	}
	if _, err := s.CheckProfile(y); err == nil {
		t.Fatal("check accepted it")
	}
}

// A loop through a gone line that the profile has is the same loop
// whatever else changes: an unrelated group goes, the group in it is
// renamed.
func TestChainLoopWarningStable(t *testing.T) {
	s, serve := chainService(t)
	cur := s.GetProfile(true)
	y := strings.Replace(cur.YAML, "groups:\n", "groups:\n    - {name: G, type: select, proxies: [JP-1, Home]}\n    - {name: Pick, type: select, proxies: [Home, JP-1]}\n", 1)
	y = strings.Replace(y, "rules:\n", "via:\n    JP-1: G\nrules:\n", 1)
	if _, err := s.PutProfile(api.Profile{YAML: y, Revision: cur.Revision}); err == nil {
		t.Fatal("a real loop was written")
	}
	// It is in the profile already (written before JP-1 came back, by
	// hand): drop JP-1, write it, then change other things.
	serve("HK-1")
	cur = s.GetProfile(true)
	y = strings.Replace(cur.YAML, "groups:\n", "groups:\n    - {name: G, type: select, proxies: [JP-1, Home]}\n    - {name: Pick, type: select, proxies: [Home, JP-1]}\n", 1)
	y = strings.Replace(y, "rules:\n", "via:\n    JP-1: G\nrules:\n", 1)
	s.mu.Lock()
	p, err := profile.Parse([]byte(y))
	if err == nil {
		s.prof = p // as a hand edit loaded from disk would be
	}
	s.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.RemoveGroup(api.GroupRemove{Name: "Pick"}); err != nil {
		t.Fatalf("remove an unrelated group: %v", err)
	}
	g := profile.Group{Name: "G2", Type: profile.GroupSelect, Proxies: []string{"JP-1", "Home"}}
	if _, err := s.SetGroup(api.GroupSet{OldName: "G", Group: g}); err != nil {
		t.Fatalf("rename the group in the loop: %v", err)
	}
}
