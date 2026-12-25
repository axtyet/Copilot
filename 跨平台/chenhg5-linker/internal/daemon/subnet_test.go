package daemon

import (
	"context"
	"encoding/json"
	"net/netip"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/netinfo"
	"github.com/chenhg5/linker/internal/route"
)

func TestSubnetCompileExplainAndNetworkChangeShareSnapshot(t *testing.T) {
	s, c, _ := newPolicyService(t)
	s.prof.NetworkPolicies = nil
	cafe := cafeNet
	cafe.Addrs = []netip.Prefix{netip.MustParsePrefix("172.16.0.22/24")}
	s.setNetwork(cafe)
	line := "AND,((SUBNET,192.168.1.0/24),(SUBNET,ROUTER:192.168.1.1),(PROTOCOL,TCP)),DIRECT"
	if _, err := s.AddRule(api.RuleAdd{Rule: line, Position: 0}); err != nil {
		t.Fatal(err)
	}
	starts := c.starts
	ex, err := s.Explain(context.Background(), api.ExplainRequest{Request: route.Request{Host: "example.com"}, Verbose: true})
	if err != nil || ex.Rule == line || ex.Steps[0].Result != "no-match" {
		t.Fatalf("cafe explanation %+v %v", ex, err)
	}
	home := homeNet
	home.Addrs = []netip.Prefix{netip.MustParsePrefix("192.168.1.22/24")}
	s.setNetwork(home)
	if c.starts != starts+1 {
		t.Fatalf("nested SUBNET did not reload exactly once: %d -> %d", starts, c.starts)
	}
	ex, err = s.Explain(context.Background(), api.ExplainRequest{Request: route.Request{Host: "example.com"}, Verbose: true})
	if err != nil || ex.Rule != line || len(ex.Uncertain) != 0 {
		t.Fatalf("home explanation %+v %v", ex, err)
	}
	var cfg struct {
		Route struct {
			Rules []map[string]any `json:"rules"`
		} `json:"route"`
	}
	if err := json.Unmarshal([]byte(c.cfgs[len(c.cfgs)-1]), &cfg); err != nil {
		t.Fatal(err)
	}
	found := false
	for _, r := range cfg.Route.Rules {
		if r["outbound"] == "DIRECT" && r["type"] == "logical" {
			found = true
			for _, part := range r["rules"].([]any) {
				if part.(map[string]any)["invert"] == true {
					t.Fatalf("home subnet compiled false: %+v", r)
				}
			}
		}
	}
	if !found {
		t.Fatal("compiled SUBNET rule missing")
	}
	s.setNetwork(home)
	if c.starts != starts+1 {
		t.Fatal("unchanged network reloaded again")
	}
}

func TestSubnetUnknownNetworkAndOverlayExplain(t *testing.T) {
	s, _, _ := newPolicyService(t)
	s.prof.NetworkPolicies = nil
	s.prof.Rules = []string{"NOT,((SUBNET,SSID:Office)),DIRECT", "MATCH,Proxy"}
	ex, err := s.Explain(context.Background(), api.ExplainRequest{Request: route.Request{Host: "example.com"}, Verbose: true})
	if err != nil || len(ex.Uncertain) != 1 || ex.Steps[0].Result != "unknown" {
		t.Fatalf("hidden SSID %+v %v", ex, err)
	}
	s.netOv.mode = "direct"
	ex, err = s.Explain(context.Background(), api.ExplainRequest{Request: route.Request{Host: "example.com"}})
	if err != nil || ex.Mode != "direct" || ex.Policy != "DIRECT" {
		t.Fatalf("overlay mode %+v %v", ex, err)
	}
}

func TestRunReadsNetworkBeforeResumingSubnetProfile(t *testing.T) {
	s, c, _ := newPolicyService(t)
	if err := c.Stop(); err != nil {
		t.Fatal(err)
	}
	s.prof.NetworkPolicies = nil
	s.prof.Rules = []string{"SUBNET,ROUTER:192.168.1.1,DIRECT", "MATCH,Proxy"}
	s.st.Running = true
	s.netKnown = false
	s.netRead = func(context.Context) (netinfo.Snapshot, error) { return homeNet, nil }
	ctx, cancel := context.WithCancel(context.Background())
	ready := make(chan struct{})
	done := make(chan error, 1)
	go func() { done <- Run(ctx, s, RunOptions{Addr: "127.0.0.1:0", Ready: ready}) }()
	select {
	case <-ready:
		s.mu.Lock()
		running := c.Running()
		s.mu.Unlock()
		if !running {
			t.Error("saved SUBNET profile did not resume")
		}
	case <-time.After(5 * time.Second):
		t.Error("daemon did not become ready")
	}
	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("daemon did not stop")
	}
}
