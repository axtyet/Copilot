package daemon

import (
	"context"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/netinfo"
	"github.com/chenhg5/linker/internal/profile"
)

// liveCore runs nothing but remembers what it was told, like a real core:
// its select groups follow Start's config and Select.
type liveCore struct {
	nopCore
	on      bool
	starts  int
	cfgs    []string
	sel     map[string]string
	selects []string
}

func (c *liveCore) Check([]byte) error { return nil }
func (c *liveCore) Start(cfg []byte) error {
	c.on, c.starts = true, c.starts+1
	c.cfgs = append(c.cfgs, string(cfg))
	return nil
}
func (c *liveCore) Stop() error   { c.on = false; return nil }
func (c *liveCore) Running() bool { return c.on }
func (c *liveCore) Select(g, m string) error {
	if c.sel == nil {
		c.sel = map[string]string{}
	}
	c.sel[g] = m
	c.selects = append(c.selects, g+"="+m)
	return nil
}
func (c *liveCore) Groups() ([]core.GroupState, error) {
	return []core.GroupState{{Name: "Proxy", Type: "select", Members: []string{"hk", "jp"}, Selected: c.sel["Proxy"]}}, nil
}
func (c *liveCore) Totals() (int64, int64, error)           { return 0, 0, nil }
func (c *liveCore) Connections() ([]core.Connection, error) { return nil, nil }
func (c *liveCore) CloseConnection(string) error            { return nil }

const policyProfile = `mode: rule
listen: 127.0.0.1:27991
proxies:
  - {name: hk, type: socks, server: 10.0.0.1, port: 1080}
  - {name: jp, type: socks, server: 10.0.0.2, port: 1080}
groups:
  - {name: Proxy, type: select, proxies: [hk, jp]}
rules:
  - MATCH,Proxy
network_policies:
  - name: Home
    match: {router: ["a4:2b:b0:01:02:03"]}
    mode: direct
  - name: Office
    match: {cidr: [10.20.0.0/16]}
    select: {Proxy: jp}
`

var (
	homeNet   = netinfo.Snapshot{Interface: "en0", Type: netinfo.TypeWiFi, Gateway: netip.MustParseAddr("192.168.1.1"), RouterMAC: "a4:2b:b0:01:02:03", SSIDHidden: true}
	officeNet = netinfo.Snapshot{Interface: "en4", Type: netinfo.TypeEthernet, Addrs: []netip.Prefix{netip.MustParsePrefix("10.20.3.4/16")}, Gateway: netip.MustParseAddr("10.20.0.1"), RouterMAC: "00:aa:bb:cc:dd:ee"}
	cafeNet   = netinfo.Snapshot{Interface: "en0", Type: netinfo.TypeWiFi, Gateway: netip.MustParseAddr("172.16.0.1"), RouterMAC: "00:11:22:33:44:55", SSIDHidden: true}
)

func newPolicyService(t *testing.T) (*Service, *liveCore, string) {
	t.Helper()
	home := t.TempDir()
	if err := os.WriteFile(filepath.Join(home, "profile.yaml"), []byte(policyProfile), 0o600); err != nil {
		t.Fatal(err)
	}
	c := &liveCore{}
	s, err := New(Config{Home: home, Core: c, SystemProxy: nopProxy{}})
	if err != nil {
		t.Fatal(err)
	}
	s.setNetwork(cafeNet)
	if _, err := s.Start(api.StartRequest{}); err != nil {
		t.Fatal(err)
	}
	// The person picked hk by hand.
	if _, err := s.Select(api.SelectRequest{Group: "Proxy", Member: "hk"}); err != nil {
		t.Fatal(err)
	}
	return s, c, home
}

func TestNetworkPolicySwitching(t *testing.T) {
	s, c, home := newPolicyService(t)
	starts := c.starts

	// The office sets a line: switched live, no reload.
	s.setNetwork(officeNet)
	if c.starts != starts || c.sel["Proxy"] != "jp" {
		t.Fatalf("office: starts %d->%d, Proxy=%q", starts, c.starts, c.sel["Proxy"])
	}
	if st := s.Status(); st.NetworkPolicy != "Office" || st.Mode != "rule" {
		t.Fatalf("office status = %+v", st)
	}
	// The same network again changes nothing.
	s.setNetwork(officeNet)
	if c.starts != starts || len(c.selects) != 2 {
		t.Fatalf("same network: starts %d, selects %v", c.starts, c.selects)
	}

	// Home sets a mode: one reload, in direct mode; Proxy goes back to hk.
	s.setNetwork(homeNet)
	if c.starts != starts+1 || !strings.Contains(c.cfgs[len(c.cfgs)-1], `"final": "DIRECT"`) && !strings.Contains(c.cfgs[len(c.cfgs)-1], `"DIRECT"`) {
		t.Fatalf("home: starts %d, cfg %.200s", c.starts, c.cfgs[len(c.cfgs)-1])
	}
	if st := s.Status(); st.Mode != "direct" || st.NetworkPolicy != "Home" {
		t.Fatalf("home status = %+v", st)
	}
	if c.sel["Proxy"] != "hk" {
		t.Fatalf("home: Proxy=%q, want the person's hk", c.sel["Proxy"])
	}

	// Nothing of it was saved: the profile is still rule, the saved pick hk.
	b, _ := os.ReadFile(filepath.Join(home, "profile.yaml"))
	st, _ := os.ReadFile(filepath.Join(home, "state.json"))
	if !strings.Contains(string(b), "mode: rule") || strings.Contains(string(st), `"jp"`) {
		t.Fatalf("saved:\n%s\n%s", b, st)
	}

	// Another network: back to rule mode (one reload) and hk.
	s.setNetwork(cafeNet)
	if st := s.Status(); c.starts != starts+2 || st.Mode != "rule" || st.NetworkPolicy != "" || c.sel["Proxy"] != "hk" {
		t.Fatalf("cafe: starts %d, status %+v, Proxy=%q", c.starts, st, c.sel["Proxy"])
	}
	if ev := s.Events(20); !strings.Contains(eventText(ev), `on the network of "Office": Proxy → jp`) || !strings.Contains(eventText(ev), `left the network of "Home"`) {
		t.Fatalf("events: %s", eventText(ev))
	}
}

func eventText(ev api.EventList) string {
	var b strings.Builder
	for _, e := range ev.Events {
		b.WriteString(e.Text + "\n")
	}
	return b.String()
}

func TestNetworkPolicyHandChoiceWins(t *testing.T) {
	s, c, _ := newPolicyService(t)
	s.setNetwork(officeNet)
	// Picked by hand on this network: it stays, and is the person's.
	if _, err := s.Select(api.SelectRequest{Group: "Proxy", Member: "hk"}); err != nil {
		t.Fatal(err)
	}
	if n := s.NetworkInfo(); n.Policy != "Office" || len(n.Select) != 0 {
		t.Fatalf("after hand pick: %+v", n)
	}
	// A reload (another setting) keeps hk.
	if _, err := s.SetMode(api.ModeRequest{Mode: "global"}); err != nil {
		t.Fatal(err)
	}
	if c.sel["Proxy"] != "hk" {
		t.Fatalf("after reload Proxy=%q", c.sel["Proxy"])
	}

	// At home, the mode chosen by hand wins over the policy's direct.
	s.setNetwork(homeNet)
	if s.Status().Mode != "direct" {
		t.Fatal("home did not set direct")
	}
	if _, err := s.SetMode(api.ModeRequest{Mode: "rule"}); err != nil {
		t.Fatal(err)
	}
	if st := s.Status(); st.Mode != "rule" || st.NetworkPolicy != "Home" {
		t.Fatalf("hand mode at home: %+v", st)
	}
}

func TestSetNetworkPolicyHere(t *testing.T) {
	s, _, _ := newPolicyService(t)
	s.setNetwork(cafeNet)
	ch, err := s.SetNetworkPolicy(api.NetworkPolicyRequest{Policy: profileNetworkPolicy("Cafe", "direct"), Here: true})
	if err != nil || !ch.Applied {
		t.Fatalf("%+v %v", ch, err)
	}
	n := s.NetworkInfo()
	if n.Policy != "Cafe" || len(n.Policies) != 3 || n.Policies[2].Match.Router[0] != cafeNet.RouterMAC || s.Status().Mode != "direct" {
		t.Fatalf("after add: %+v", n)
	}
	if _, err := s.SetNetworkPolicy(api.NetworkPolicyRequest{Remove: "Cafe"}); err != nil {
		t.Fatal(err)
	}
	if n := s.NetworkInfo(); n.Policy != "" || len(n.Policies) != 2 || s.Status().Mode != "rule" {
		t.Fatalf("after remove: %+v", n)
	}
	if _, err := s.SetNetworkPolicy(api.NetworkPolicyRequest{Remove: "Nope"}); err == nil {
		t.Fatal("removing a missing policy")
	}
	// A policy that does not validate changes nothing.
	bad := profileNetworkPolicy("Bad", "")
	if _, err := s.SetNetworkPolicy(api.NetworkPolicyRequest{Policy: bad, Here: true}); err == nil {
		t.Fatal("policy without mode or select accepted")
	}
	if n := s.NetworkInfo(); len(n.Policies) != 2 {
		t.Fatalf("bad policy saved: %+v", n.Policies)
	}
}

func TestRemovingPolicyRestoresPick(t *testing.T) {
	s, c, home := newPolicyService(t)
	s.setNetwork(officeNet)
	if _, err := s.SetNetworkPolicy(api.NetworkPolicyRequest{Remove: "Office"}); err != nil {
		t.Fatal(err)
	}
	st, _ := os.ReadFile(filepath.Join(home, "state.json"))
	if c.sel["Proxy"] != "hk" || strings.Contains(string(st), `"jp"`) {
		t.Fatalf("Proxy=%q state=%s", c.sel["Proxy"], st)
	}
}

func TestWatchNetworkReads(t *testing.T) {
	s, _, _ := newPolicyService(t)
	s.netRead = func(context.Context) (netinfo.Snapshot, error) { return officeNet, nil }
	s.refreshNetwork(context.Background())
	if n, known := s.Network(); !known || n.Interface != "en4" || s.NetworkInfo().Policy != "Office" {
		t.Fatalf("network = %+v %v", n, known)
	}
}

func profileNetworkPolicy(name, mode string) profile.NetworkPolicy {
	return profile.NetworkPolicy{Name: name, Mode: mode}
}

// A network policy's mode change reloads the core from the saved profile,
// so device rules (SRC-IP-CIDR, written by RouteDevice) stay: compiled
// whenever the mode in force is rule, kept in the profile throughout.
func TestNetworkPolicyReloadKeepsDeviceRules(t *testing.T) {
	s, c, home := newPolicyService(t)
	if _, err := s.RouteDevice(api.DeviceRoute{IP: "192.168.1.50", Via: "direct"}); err != nil {
		t.Fatal(err)
	}
	compiled := func() bool { return strings.Contains(c.cfgs[len(c.cfgs)-1], "192.168.1.50/32") }
	saved := func() bool {
		b, _ := os.ReadFile(filepath.Join(home, "profile.yaml"))
		return strings.Contains(string(b), "SRC-IP-CIDR,192.168.1.50/32")
	}
	if !compiled() || !saved() {
		t.Fatalf("device rule missing before: compiled=%v saved=%v", compiled(), saved())
	}

	// Home: direct mode (reload). Direct sends everything direct, as when
	// picked by hand, but the rule stays saved.
	starts := c.starts
	s.setNetwork(homeNet)
	if c.starts != starts+1 || !saved() {
		t.Fatalf("home: starts %d->%d saved=%v", starts, c.starts, saved())
	}
	// Leaving: rule mode again (reload) with the device rule compiled.
	s.setNetwork(cafeNet)
	if c.starts != starts+2 || !compiled() || !saved() {
		t.Fatalf("back: starts %d compiled=%v saved=%v", c.starts, compiled(), saved())
	}

	// A policy that switches to rule mode from global compiles it too.
	if _, err := s.SetMode(api.ModeRequest{Mode: "global"}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.SetNetworkPolicy(api.NetworkPolicyRequest{Policy: profile.NetworkPolicy{Name: "Office", Mode: "rule",
		Match: netinfo.Matcher{CIDR: []netip.Prefix{netip.MustParsePrefix("10.20.0.0/16")}}}}); err != nil {
		t.Fatal(err)
	}
	starts = c.starts
	s.setNetwork(officeNet)
	if c.starts != starts+1 || s.Status().Mode != "rule" || !compiled() || !saved() {
		t.Fatalf("office: starts %d->%d mode %s compiled=%v saved=%v", starts, c.starts, s.Status().Mode, compiled(), saved())
	}
}

func TestNetWatchStep(t *testing.T) {
	t0 := time.Now()
	w := netWatch{last: "a", full: t0, wall: t0.Round(0)}
	at := func(d time.Duration) time.Time { return t0.Add(d) }
	if w.step("a", at(5*time.Second)) {
		t.Fatal("refresh with nothing changed")
	}
	// A change is read once it holds for a second look.
	if w.step("b", at(10*time.Second)) || !w.step("b", at(15*time.Second)) {
		t.Fatal("settled change not read")
	}
	// A blip that goes back is not read.
	if w.step("x", at(20*time.Second)) || w.step("b", at(25*time.Second)) {
		t.Fatal("blip read")
	}
	// Every minute regardless.
	if !w.step("b", at(76*time.Second)) {
		t.Fatal("no read after a minute")
	}
	// Waking up: the monotonic clock moved 5 s, the wall clock 2 hours.
	mono := at(81 * time.Second)
	w.wall = w.wall.Add(-2 * time.Hour)
	if !w.step("b", mono) {
		t.Fatal("no read after waking up on the same addresses")
	}
}

// resetCore is a liveCore that counts network resets.
type resetCore struct {
	liveCore
	resets int
}

func (c *resetCore) ResetNetwork() error { c.resets++; return nil }

// TestNetworkMoveResetsTheCore: moving to another network (another Wi-Fi
// on the same interface included) has the core end open connections,
// whose sockets belong to the old network; new local addresses alone (an
// IPv6 privacy address rotating) do not, nor does a stopped core.
func TestNetworkMoveResetsTheCore(t *testing.T) {
	s, c, now := newResetService(t)
	s.setNetwork(cafeNet)
	if c.resets != 0 {
		t.Fatalf("the first look at the network reset the core %d times", c.resets)
	}
	if _, err := s.Start(api.StartRequest{}); err != nil {
		t.Fatal(err)
	}
	*now = now.Add(time.Minute)
	rotated := cafeNet
	rotated.Addrs = []netip.Prefix{netip.MustParsePrefix("2001:db8::99/64")}
	s.setNetwork(rotated)
	if c.resets != 0 {
		t.Fatalf("a new address alone reset the core %d times", c.resets)
	}
	otherWiFi := cafeNet
	otherWiFi.Gateway, otherWiFi.RouterMAC = netip.MustParseAddr("172.16.9.1"), "00:11:22:33:44:99"
	s.setNetwork(otherWiFi)
	if c.resets != 1 {
		t.Fatalf("another Wi-Fi on the same interface: %d resets, want 1", c.resets)
	}
	if !strings.Contains(eventTexts(s), "the network changed; open connections restarted") {
		t.Errorf("events: %s", eventTexts(s))
	}
	if _, err := s.Stop(); err != nil {
		t.Fatal(err)
	}
	*now = now.Add(time.Minute)
	s.setNetwork(cafeNet)
	if c.resets != 1 {
		t.Fatalf("a stopped core was reset")
	}
}

// newResetService is a policy service whose core counts resets, on a
// clock the test moves.
func newResetService(t *testing.T) (*Service, *resetCore, *time.Time) {
	t.Helper()
	home := t.TempDir()
	if err := os.WriteFile(filepath.Join(home, "profile.yaml"), []byte(policyProfile), 0o600); err != nil {
		t.Fatal(err)
	}
	c := &resetCore{}
	s, err := New(Config{Home: home, Core: c, SystemProxy: nopProxy{}})
	if err != nil {
		t.Fatal(err)
	}
	now := time.Date(2026, 1, 2, 3, 4, 5, 0, time.UTC)
	s.clock = func() time.Time { return now }
	return s, c, &now
}

// TestMovedNetworkUnknownSides: the router's MAC address and the Wi-Fi
// name can read empty for a while (an expired neighbour entry, no
// location permission, mid-roam); empty is unknown, never a move, so
// value -> empty -> value does not end connections twice. Two known
// values that differ are a move.
func TestMovedNetworkUnknownSides(t *testing.T) {
	named := cafeNet
	named.SSID, named.SSIDHidden = "Cafe", false
	noMAC := named
	noMAC.RouterMAC = ""
	noSSID := named
	noSSID.SSID = ""
	otherMAC := named
	otherMAC.RouterMAC = "00:11:22:33:44:99"
	otherSSID := named
	otherSSID.SSID = "Library"
	for _, tc := range []struct {
		name string
		a, b netinfo.Snapshot
		want bool
	}{
		{"same", named, named, false},
		{"router MAC gone", named, noMAC, false},
		{"router MAC back", noMAC, named, false},
		{"Wi-Fi name gone", named, noSSID, false},
		{"Wi-Fi name back", noSSID, named, false},
		{"both gone", named, func() netinfo.Snapshot { b := noMAC; b.SSID = ""; return b }(), false},
		{"another router", named, otherMAC, true},
		{"another Wi-Fi name", named, otherSSID, true},
		{"another gateway", named, func() netinfo.Snapshot { b := named; b.Gateway = netip.MustParseAddr("172.16.9.1"); return b }(), true},
		{"another interface", named, func() netinfo.Snapshot { b := named; b.Interface = "en1"; return b }(), true},
	} {
		if got := movedNetwork(tc.a, tc.b); got != tc.want {
			t.Errorf("%s: moved = %v, want %v", tc.name, got, tc.want)
		}
	}
}

// TestNetworkFlapsDoNotReset: a router MAC or Wi-Fi name that reads
// empty and comes back ends no connections, through setNetwork as a
// whole.
func TestNetworkFlapsDoNotReset(t *testing.T) {
	s, c, now := newResetService(t)
	named := cafeNet
	named.SSID, named.SSIDHidden = "Cafe", false
	s.setNetwork(named)
	if _, err := s.Start(api.StartRequest{}); err != nil {
		t.Fatal(err)
	}
	noMAC := named
	noMAC.RouterMAC = ""
	noSSID := named
	noSSID.SSID = ""
	for _, n := range []netinfo.Snapshot{noMAC, named, noSSID, named, noMAC, named} {
		*now = now.Add(time.Minute)
		s.setNetwork(n)
	}
	if c.resets != 0 {
		t.Fatalf("value -> empty -> value: %d resets, want 0; events: %s", c.resets, eventTexts(s))
	}
}

// TestNetworkResetGuard: no reset within resetAfterStart of the core
// starting (it has no connections from before), and at most one per
// resetEvery, so a network that flaps between two real values does not
// end connections each time.
func TestNetworkResetGuard(t *testing.T) {
	s, c, now := newResetService(t)
	s.setNetwork(cafeNet)
	if _, err := s.Start(api.StartRequest{}); err != nil {
		t.Fatal(err)
	}
	other := cafeNet
	other.RouterMAC = "00:11:22:33:44:99"

	*now = now.Add(resetAfterStart - time.Second)
	s.setNetwork(other)
	if c.resets != 0 {
		t.Fatalf("a move right after the core started reset it")
	}
	*now = now.Add(2 * time.Second)
	s.setNetwork(cafeNet)
	if c.resets != 1 {
		t.Fatalf("a move after the start's grace: %d resets, want 1", c.resets)
	}
	*now = now.Add(resetEvery - time.Second)
	s.setNetwork(other)
	if c.resets != 1 {
		t.Fatalf("a second move within %v reset again", resetEvery)
	}
	s.resetCoreNetwork("the computer woke from sleep")
	if c.resets != 1 {
		t.Fatalf("a wake within %v of the last reset reset again", resetEvery)
	}
	*now = now.Add(2 * time.Second)
	s.setNetwork(cafeNet)
	if c.resets != 2 {
		t.Fatalf("a move %v after the last reset: %d resets, want 2", resetEvery, c.resets)
	}
}

func eventTexts(s *Service) string {
	var b strings.Builder
	for _, e := range s.Events(0).Events {
		b.WriteString(e.Text + "\n")
	}
	return b.String()
}

// TestNetWatchStepNotesWaking: the step after a sleep says so, once.
func TestNetWatchStepNotesWaking(t *testing.T) {
	t0 := time.Now()
	w := netWatch{last: "a", full: t0, wall: t0.Round(0)}
	if w.step("a", t0.Add(5*time.Second)); w.woke {
		t.Fatal("woke without a sleep")
	}
	w.wall = w.wall.Add(-2 * time.Hour)
	if w.step("a", t0.Add(10*time.Second)); !w.woke {
		t.Fatal("waking not noted")
	}
	if w.step("a", t0.Add(15*time.Second)); w.woke {
		t.Fatal("waking noted twice")
	}
}

// A policy's DNS hosts apply on its network only (#607): laid over
// dns.hosts in the built config (one reload), explained as the policy's,
// gone when the network changes; dns.hosts itself is never rewritten.
func TestNetworkPolicyHosts(t *testing.T) {
	s, c, home := newPolicyService(t)
	for name, ip := range map[string]string{"bi.example.com": "203.0.113.9", "nas.example.com": "203.0.113.10"} {
		if _, err := s.SetDNSHost(api.DNSHostSet{Name: name, Addresses: profile.HostValue{ip}}); err != nil {
			t.Fatal(err)
		}
	}
	pol := profile.NetworkPolicy{Name: "Office", Match: netinfo.Matcher{CIDR: []netip.Prefix{netip.MustParsePrefix("10.20.0.0/16")}},
		Hosts: map[string]profile.HostValue{"bi.example.com": {"10.20.0.33"}, "+.internal.example.com": {"10.20.0.34"}}}
	if _, err := s.SetNetworkPolicy(api.NetworkPolicyRequest{Policy: pol}); err != nil {
		t.Fatal(err)
	}
	last := func() string { return c.cfgs[len(c.cfgs)-1] }
	if strings.Contains(last(), "10.20.0.33") {
		t.Fatal("the policy's hosts off its network")
	}
	starts := c.starts
	s.setNetwork(officeNet)
	if c.starts != starts+1 || !strings.Contains(last(), "10.20.0.33") || !strings.Contains(last(), "10.20.0.34") || strings.Contains(last(), "203.0.113.9") || !strings.Contains(last(), "203.0.113.10") {
		t.Fatalf("office: starts %d->%d\n%s", starts, c.starts, last())
	}
	if n := s.NetworkInfo(); n.Policy != "Office" || n.Hosts["bi.example.com"][0] != "10.20.0.33" {
		t.Fatalf("network: %+v", n)
	}
	q, err := s.DNSQuery(context.Background(), api.DNSQuery{Name: "bi.example.com"})
	if err != nil || q.NetworkPolicy != "Office" || len(q.Hosts) != 1 || q.Hosts[0] != "10.20.0.33" || !strings.Contains(q.Reason, `network policy "Office"`) {
		t.Fatalf("explain bi: %v %+v", err, q)
	}
	if q, _ := s.DNSQuery(context.Background(), api.DNSQuery{Name: "app.internal.example.com"}); q == nil || q.NetworkPolicy != "Office" || q.Hosts[0] != "10.20.0.34" {
		t.Fatalf("explain a subdomain: %+v", q)
	}
	if q, _ := s.DNSQuery(context.Background(), api.DNSQuery{Name: "nas.example.com"}); q == nil || q.NetworkPolicy != "" || q.Hosts[0] != "203.0.113.10" {
		t.Fatalf("explain dns.hosts' own: %+v", q)
	}
	if ev := eventText(s.Events(20)); !strings.Contains(ev, `on the network of "Office": 2 DNS hosts`) {
		t.Fatalf("events: %s", ev)
	}

	// Another network: one reload, back to dns.hosts.
	s.setNetwork(cafeNet)
	if c.starts != starts+2 || strings.Contains(last(), "10.20.0.33") || !strings.Contains(last(), "203.0.113.9") {
		t.Fatalf("cafe: starts %d\n%s", c.starts, last())
	}
	if q, _ := s.DNSQuery(context.Background(), api.DNSQuery{Name: "bi.example.com"}); q == nil || q.NetworkPolicy != "" || q.Hosts[0] != "203.0.113.9" {
		t.Fatalf("explain off the network: %+v", q)
	}
	b, _ := os.ReadFile(filepath.Join(home, "profile.yaml"))
	p, err := profile.Parse(b)
	if err != nil || p.DNS.Hosts["bi.example.com"][0] != "203.0.113.9" || p.NetworkPolicies[1].Hosts["bi.example.com"][0] != "10.20.0.33" {
		t.Fatalf("saved: %v\n%s", err, b)
	}
}

// TestNeedsRebind: the interface alone decides, not what the two networks
// share (gateway, router): #620.
func TestNeedsRebind(t *testing.T) {
	for _, tc := range []struct {
		name     string
		ran, now string
		upFor    time.Duration
		want     bool
	}{
		{"same interface", "en0", "en0", time.Hour, false},
		{"Wi-Fi to Ethernet", "en0", "en8", time.Hour, true},
		{"Ethernet to Wi-Fi", "en8", "en0", rebindAfterStart, true},
		{"offline", "en0", "", time.Hour, false},
		{"not known at the start", "", "en8", time.Hour, false},
		{"changed just before the start", "en0", "en8", rebindAfterStart - time.Second, false},
	} {
		if got := needsRebind(tc.ran, tc.now, tc.upFor); got != tc.want {
			t.Errorf("%s: %v, want %v", tc.name, got, tc.want)
		}
	}
}

// helperResetCore is a resetCore that can run enhanced mode.
type helperResetCore struct{ *resetCore }

func (helperResetCore) UseRemote(bool) error             { return nil }
func (helperResetCore) Remoted() bool                    { return true }
func (helperResetCore) HelperReady(context.Context) bool { return true }

// TestInterfaceChangeRestartsEnhancedMode: another default interface
// behind the same gateway and router restarts the core once in enhanced
// mode, also with a moment offline in between; without enhanced mode, or
// where the core is not restarted for it, it does not.
func TestInterfaceChangeRestartsEnhancedMode(t *testing.T) {
	wifi := cafeNet
	wired := cafeNet
	wired.Interface, wired.Type, wired.SSIDHidden = "en8", netinfo.TypeEthernet, false
	run := func(t *testing.T, tun, rebinds bool, nets ...netinfo.Snapshot) (int, *Service) {
		s, c, now := newResetService(t)
		s.core, s.rebinds = helperResetCore{c}, rebinds
		s.prof.TUN = tun
		s.setNetwork(wifi)
		s.mu.Lock()
		_, _, cfg, err := s.build(s.prof)
		if err == nil {
			err = s.startCore(cfg)
		}
		s.mu.Unlock()
		if err != nil {
			t.Fatal(err)
		}
		starts := c.starts
		for _, n := range nets {
			*now = now.Add(time.Minute)
			s.setNetwork(n)
		}
		return c.starts - starts, s
	}
	n, s := run(t, true, true, wired, wired)
	if n != 1 || !strings.Contains(eventTexts(s), "changed from en0 to en8") {
		t.Errorf("Wi-Fi to Ethernet: %d restarts, want 1; events: %s", n, eventTexts(s))
	}
	if n, _ := run(t, true, true, netinfo.Snapshot{}, wired); n != 1 {
		t.Errorf("offline in between: %d restarts, want 1", n)
	}
	if n, _ := run(t, true, true, netinfo.Snapshot{}, wifi); n != 0 {
		t.Errorf("offline and back on the same interface: %d restarts, want 0", n)
	}
	if n, _ := run(t, true, true, wired, wifi); n != 2 {
		t.Errorf("there and back: %d restarts, want 2", n)
	}
	if n, _ := run(t, false, true, wired); n != 0 {
		t.Errorf("without enhanced mode: %d restarts, want 0", n)
	}
	if n, _ := run(t, true, false, wired); n != 0 {
		t.Errorf("on another system: %d restarts, want 0", n)
	}
}
