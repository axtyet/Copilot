package killswitch

import (
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"
)

type fakeFW struct {
	mu      sync.Mutex
	plans   []Plan
	clears  int
	failErr error
}

func (f *fakeFW) Apply(p Plan) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.failErr != nil {
		return f.failErr
	}
	f.plans = append(f.plans, p)
	return nil
}
func (f *fakeFW) Clear() error { f.mu.Lock(); defer f.mu.Unlock(); f.clears++; return nil }

func (f *fakeFW) last() Plan {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.plans[len(f.plans)-1]
}

func TestArmLiftAndRestore(t *testing.T) {
	dir := t.TempDir()
	fw := &fakeFW{}
	self := Self{UID: 0}
	m := New(dir, fw, self)
	if err := m.Restore(); err != nil || len(fw.plans) != 0 || m.Armed() {
		t.Fatalf("fresh Helper: restore %v, plans %d, armed %v", err, len(fw.plans), m.Armed())
	}
	if err := m.Follow(true, "tun0"); err != nil || len(fw.plans) != 0 {
		t.Fatalf("not armed: the TUN alone applies nothing (%v, %d)", err, len(fw.plans))
	}
	if err := m.Set(true); err != nil {
		t.Fatal(err)
	}
	if !m.Armed() || fw.last().TUN != "tun0" {
		t.Fatalf("armed with the core running: %+v", fw.last())
	}
	if runtime.GOOS != "windows" {
		if fi, err := os.Stat(filepath.Join(dir, "kill-switch.json")); err != nil || fi.Mode().Perm() != 0o600 {
			t.Fatalf("state file: %v %v", fi, err)
		}
	}
	// The core stops (a crash, a reload): the block stays, without the TUN.
	if err := m.Follow(false, ""); err != nil || fw.last().TUN != "" || !m.Armed() {
		t.Fatalf("core gone: %+v armed %v", fw.last(), m.Armed())
	}

	// A new Helper (after a crash, at boot) holds the block again before
	// anything else.
	fw2 := &fakeFW{}
	m2 := New(dir, fw2, self)
	if err := m2.Restore(); err != nil || len(fw2.plans) != 1 || fw2.last().TUN != "" || !m2.Armed() {
		t.Fatalf("restore: %v %+v", err, fw2.plans)
	}
	if err := m2.Set(false); err != nil || fw2.clears != 1 || m2.Armed() {
		t.Fatalf("lift: %v clears %d", err, fw2.clears)
	}
	if _, err := os.Stat(filepath.Join(dir, "kill-switch.json")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("lifted: the state file stays: %v", err)
	}
	fw3 := &fakeFW{}
	if err := New(dir, fw3, self).Restore(); err != nil || len(fw3.plans) != 0 {
		t.Fatalf("after a lift a new Helper blocks nothing: %v %d", err, len(fw3.plans))
	}
}

func TestUnreadableStateKeepsBlocking(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "kill-switch.json"), []byte("{"), 0o600); err != nil {
		t.Fatal(err)
	}
	fw := &fakeFW{}
	m := New(dir, fw, Self{})
	if err := m.Restore(); err == nil || len(fw.plans) != 1 || !m.Armed() {
		t.Fatalf("a damaged state file must keep the block: %v %d", err, len(fw.plans))
	}
}

func TestArmFailsWhenFirewallFails(t *testing.T) {
	fw := &fakeFW{failErr: ErrUnsupported}
	m := New(t.TempDir(), fw, Self{})
	if err := m.Set(true); !errors.Is(err, ErrUnsupported) {
		t.Fatalf("arm on a system without a firewall: %v", err)
	}
}

func TestNFTRuleset(t *testing.T) {
	got, err := NFT(NFTTable("dev.linker.helper"), Plan{TUN: "tun0", Self: Self{CgroupPath: "system.slice/dev.linker.helper.service", CgroupLevel: 2}})
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		"table inet linker_killswitch_dev_linker_helper {}\ndelete table inet linker_killswitch_dev_linker_helper\n",
		"type filter hook output priority 0; policy drop;",
		`oifname "lo" accept`,
		`oifname "tun0" accept`,
		`socket cgroupv2 level 2 "system.slice/dev.linker.helper.service" accept`,
		"ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 100.64.0.0/10, 224.0.0.0/4, 255.255.255.255/32 } accept",
		"ip6 daddr { fe80::/10, fc00::/7, ff00::/8 } accept",
		"udp sport 68 udp dport 67 accept",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("missing %q in\n%s", want, got)
		}
	}
	got, _ = NFT("t", Plan{Self: Self{UID: 0}})
	if strings.Contains(got, "tun0") || !strings.Contains(got, "meta skuid 0 accept") || strings.Contains(got, "cgroupv2") {
		t.Errorf("core not running, no service cgroup:\n%s", got)
	}
	if PFAnchor("dev.linker.helper.preview") != "com.apple/linker.killswitch.dev_linker_helper_preview" {
		t.Error(PFAnchor("dev.linker.helper.preview"))
	}
	if _, err := NFT("t", Plan{TUN: `tun0" accept; drop`}); err == nil {
		t.Error("a bad interface name must be refused")
	}
}

func TestPFRuleset(t *testing.T) {
	got, err := PF(Plan{TUN: "utun5", CoreUp: true, Self: Self{UID: 0}})
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		"block drop out all\n",
		"pass out quick on lo0 all\n",
		"pass out quick on utun5 all\n",
		"pass out quick proto { tcp, udp } all user 0\n",
		"pass out quick inet to { 10.0.0.0/8,",
		"pass out quick inet6 to { fe80::/10, fc00::/7, ff00::/8 }\n",
		"pass out quick inet proto udp from port 68 to port 67\n",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("missing %q in\n%s", want, got)
		}
	}
	if !strings.HasPrefix(got, "block drop out all\n") {
		t.Error("the block comes first; the quick passes after it win")
	}
	if _, err := PF(Plan{TUN: "utun5 all\npass out all"}); err == nil {
		t.Error("a bad interface name must be refused")
	}
}

func TestServiceCgroup(t *testing.T) {
	for _, tc := range []struct {
		in    string
		path  string
		level int
	}{
		{"0::/system.slice/dev.linker.helper.service\n", "system.slice/dev.linker.helper.service", 2},
		{"12:pids:/x\n0::/system.slice/linker.service\n", "system.slice/linker.service", 2},
		{"0::/user.slice/user-1000.slice/session-2.scope\n", "", 0},
		{"0::/\n", "", 0},
		{"", "", 0},
	} {
		if p, l := serviceCgroup(tc.in); p != tc.path || l != tc.level {
			t.Errorf("%q: %q %d, want %q %d", tc.in, p, l, tc.path, tc.level)
		}
	}
}

func TestDNSIsLinkersAlone(t *testing.T) {
	nft, _ := NFT("t", Plan{Self: Self{CgroupPath: "system.slice/x.service", CgroupLevel: 2}})
	self := strings.Index(nft, "socket cgroupv2")
	drop := strings.Index(nft, "meta l4proto { tcp, udp } th dport 53 drop")
	lan := strings.Index(nft, "ip daddr {")
	if self < 0 || drop < self || lan < drop {
		t.Errorf("Linker, then no DNS for others, then the LAN:\n%s", nft)
	}
	pf, _ := PF(Plan{Self: Self{UID: 0}})
	pass := strings.Index(pf, "pass out quick proto { tcp, udp } to any port 53 user 0\n")
	block := strings.Index(pf, "block drop out quick proto { tcp, udp } to any port 53\n")
	lan = strings.Index(pf, "pass out quick inet to {")
	if pass < 0 || block < pass || lan < block {
		t.Errorf("Linker's DNS, then no DNS for others, then the LAN:\n%s", pf)
	}
}

func TestPFRootOpenOnlyWhileTheCoreIsUp(t *testing.T) {
	blocking, _ := PF(Plan{Self: Self{UID: 0}})
	if strings.Contains(blocking, "all user 0") {
		t.Errorf("core down: root must not reach everything:\n%s", blocking)
	}
	for _, p := range []Plan{{CoreUp: true, Self: Self{UID: 0}}, {CoreUp: true, TUN: "utun4", Self: Self{UID: 0}}} {
		got, _ := PF(p)
		if !strings.Contains(got, "pass out quick proto { tcp, udp } all user 0\n") {
			t.Errorf("core up (%+v): root unrestricted (DIRECT):\n%s", p, got)
		}
	}
}

func TestStartingOpensThenFollows(t *testing.T) {
	fw := &fakeFW{}
	m := New(t.TempDir(), fw, Self{})
	if err := m.Set(true); err != nil {
		t.Fatal(err)
	}
	if err := m.Starting(); err != nil || !fw.last().CoreUp || fw.last().TUN != "" {
		t.Fatalf("starting: %+v %v", fw.last(), err)
	}
	if err := m.Follow(true, "tun0"); err != nil || !fw.last().CoreUp || fw.last().TUN != "tun0" {
		t.Fatalf("running: %+v %v", fw.last(), err)
	}
	if err := m.Starting(); err != nil || fw.last().TUN != "tun0" {
		t.Fatalf("a restart keeps the TUN until it is known: %+v %v", fw.last(), err)
	}
	if err := m.Follow(false, "tun0"); err != nil || fw.last().CoreUp || fw.last().TUN != "" {
		t.Fatalf("a failed start blocks again: %+v %v", fw.last(), err)
	}
}

func TestStartingIsBounded(t *testing.T) {
	fw := &fakeFW{}
	m := New(t.TempDir(), fw, Self{})
	m.startLimit = 20 * time.Millisecond
	if err := m.Set(true); err != nil {
		t.Fatal(err)
	}
	if err := m.Starting(); err != nil || !fw.last().CoreUp {
		t.Fatalf("starting: %+v %v", fw.last(), err)
	}
	deadline := time.Now().Add(5 * time.Second)
	for fw.last().CoreUp && time.Now().Before(deadline) {
		time.Sleep(5 * time.Millisecond)
	}
	if fw.last().CoreUp {
		t.Fatal("a start that never settles must block again")
	}

	// One that settles in time is not undone by its timer.
	if err := m.Starting(); err != nil {
		t.Fatal(err)
	}
	if err := m.Follow(true, "tun0"); err != nil {
		t.Fatal(err)
	}
	time.Sleep(60 * time.Millisecond)
	if p := fw.last(); !p.CoreUp || p.TUN != "tun0" {
		t.Fatalf("settled start undone: %+v", p)
	}
	// Nor is one that failed with the old core still running.
	if err := m.Starting(); err != nil {
		t.Fatal(err)
	}
	m.Settled()
	time.Sleep(60 * time.Millisecond)
	if p := fw.last(); !p.CoreUp || p.TUN != "tun0" {
		t.Fatalf("settled start undone: %+v", p)
	}
}
