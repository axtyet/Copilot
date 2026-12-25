package daemon

import (
	"os"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/api"
)

func TestSetVia(t *testing.T) {
	home := t.TempDir()
	y := "mode: rule\nlisten: 127.0.0.1:27998\nproxies:\n  - {name: Home, type: socks, server: 10.0.0.1, port: 1080}\n  - {name: HK, type: socks, server: 10.0.0.2, port: 1080}\ngroups:\n  - {name: Proxy, type: select, proxies: [Home, HK]}\n  - {name: LB, type: load-balance, proxies: [HK]}\nrules:\n  - MATCH,Proxy\n"
	if err := os.WriteFile(home+"/profile.yaml", []byte(y), 0o600); err != nil {
		t.Fatal(err)
	}
	starts := 0
	var on bool
	s, err := New(Config{Home: home, Core: countingCore{fakeCore{on: &on}, &starts}, SystemProxy: nopProxy{}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.Start(api.StartRequest{}); err != nil {
		t.Fatal(err)
	}
	if ch, err := s.SetVia(api.Via{Name: "Home", Via: "LB", DryRun: true}); err != nil || ch.Applied || len(s.Status().Via) != 0 {
		t.Fatalf("dry run: %+v %v %v", ch, err, s.Status().Via)
	}
	before := starts
	if _, err := s.SetVia(api.Via{Name: "Home", Via: "LB"}); err != nil {
		t.Fatal(err)
	}
	if s.Status().Via["Home"] != "LB" || starts == before {
		t.Fatalf("via %v, reloaded %v", s.Status().Via, starts != before)
	}
	nodes, _ := s.Nodes(false)
	if nodes.Nodes[0].Via != "LB" {
		t.Fatalf("node list %+v", nodes.Nodes[0])
	}
	// LB holds HK, so HK via Home loops: HK -> Home -> LB -> HK.
	if _, err := s.SetVia(api.Via{Name: "HK", Via: "Home"}); err == nil || !strings.Contains(err.Error(), "cycle") {
		t.Fatalf("loop accepted: %v", err)
	}
	if _, err := s.SetVia(api.Via{Name: "Nope", Via: "HK"}); err == nil {
		t.Fatal("unknown node accepted")
	}
	if _, err := s.SetVia(api.Via{Name: "Home"}); err != nil || len(s.Status().Via) != 0 {
		t.Fatalf("remove: %v %v", err, s.Status().Via)
	}
	groups, _ := s.Groups()
	for _, g := range groups {
		if g.Name == "LB" && (g.Type != "load-balance" || g.Strategy != "round-robin") {
			t.Fatalf("group %+v", g)
		}
	}
}
