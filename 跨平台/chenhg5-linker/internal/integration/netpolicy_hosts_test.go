package integration

import (
	"context"
	"fmt"
	"net/netip"
	"strings"
	"sync"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/cli"
	"github.com/chenhg5/linker/internal/daemon"
	"github.com/chenhg5/linker/internal/netinfo"
)

// A network policy's DNS hosts (#607), through the CLI and the real core:
// `netpolicy set --host` round-trips; on the policy's network the core
// answers with the policy's address, over dns.hosts; on another network
// it answers with dns.hosts' again.
func TestNetworkPolicyHostsSwitch(t *testing.T) {
	var mu sync.Mutex
	office := netinfo.Snapshot{Interface: "en4", Type: netinfo.TypeEthernet, Addrs: []netip.Prefix{netip.MustParsePrefix("192.168.68.10/24")}, Gateway: netip.MustParseAddr("192.168.68.22")}
	cafe := netinfo.Snapshot{Interface: "en0", Type: netinfo.TypeWiFi, Addrs: []netip.Prefix{netip.MustParsePrefix("172.16.0.10/24")}, Gateway: netip.MustParseAddr("172.16.0.1"), SSIDHidden: true}
	now := cafe
	harnessConfig = func(c *daemon.Config) {
		c.ReadNetwork = func(context.Context) (netinfo.Snapshot, error) {
			mu.Lock()
			defer mu.Unlock()
			return now, nil
		}
	}
	defer func() { harnessConfig = nil }()
	h := newHarness(t)
	// WatchNetwork reads the network first; with its context already
	// ended it returns right after.
	move := func(n netinfo.Snapshot) {
		mu.Lock()
		now = n
		mu.Unlock()
		ctx, cancel := context.WithCancel(context.Background())
		cancel()
		h.svc.WatchNetwork(ctx)
	}
	move(cafe)

	var ch api.Change
	h.ok(&ch, "dns", "host-set", "--name", "bi.example.com", "--value", "203.0.113.9")
	set := []string{"netpolicy", "set", "--name", "Office", "--cidr", "192.168.68.0/24", "--gateway", "192.168.68.22",
		"--host", "bi.example.com=192.168.68.33", "--host", "+.internal.example.com=192.168.68.34,192.168.68.35"}
	if code, out, _ := h.run(append(set, "--dry-run")...); code != cli.ExitDryRun || !strings.Contains(out, `"dry_run": true`) {
		t.Fatalf("dry run: exit %d\n%s", code, out)
	}
	for _, bad := range []string{"bi.example.com", "=192.168.68.33", "bi.example.com=", "bad name!=10.0.0.1"} {
		if code, _, _ := h.run("netpolicy", "set", "--name", "Office", "--cidr", "192.168.68.0/24", "--host", bad); code == 0 {
			t.Errorf("--host %q accepted", bad)
		}
	}
	var netw api.Network
	h.ok(&netw, "network", "show")
	if len(netw.Policies) != 0 {
		t.Fatalf("saved by a dry run or a bad value: %+v", netw.Policies)
	}
	h.ok(&ch, set...)
	h.ok(&netw, "network", "show")
	if len(netw.Policies) != 1 || fmt.Sprint(netw.Policies[0].Hosts["+.internal.example.com"]) != "[192.168.68.34 192.168.68.35]" || netw.Policy != "" || netw.Hosts != nil {
		t.Fatalf("network show = %+v", netw)
	}

	h.ok(&ch, "core", "start")
	defer h.run("core", "stop")
	answer := func(name string) (string, string) {
		t.Helper()
		var q api.DNSQueryResult
		h.ok(&q, "dns", "query", "--name", name)
		if !q.Live || len(q.Answers) == 0 {
			t.Fatalf("%s: no live answer: %+v", name, q)
		}
		return q.Answers[0].Data, q.NetworkPolicy
	}
	if a, pol := answer("bi.example.com"); a != "203.0.113.9" || pol != "" {
		t.Fatalf("off the network: %s %q", a, pol)
	}

	move(office)
	h.ok(&netw, "network", "show")
	if netw.Policy != "Office" || len(netw.Hosts) != 2 {
		t.Fatalf("on the office network: %+v", netw)
	}
	if a, pol := answer("bi.example.com"); a != "192.168.68.33" || pol != "Office" {
		t.Fatalf("office bi: %s %q", a, pol)
	}
	if a, pol := answer("app.internal.example.com"); a != "192.168.68.34" && a != "192.168.68.35" || pol != "Office" {
		t.Fatalf("office internal: %s %q", a, pol)
	}

	move(cafe)
	if a, pol := answer("bi.example.com"); a != "203.0.113.9" || pol != "" {
		t.Fatalf("after leaving: %s %q", a, pol)
	}
	// dns.hosts was never rewritten.
	var s api.Settings
	h.ok(&s, "settings", "show")
	if fmt.Sprint(s.DNSHosts) != "map[bi.example.com:[203.0.113.9]]" {
		t.Fatalf("dns.hosts = %v", s.DNSHosts)
	}
}
