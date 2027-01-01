package daemon

import (
	"context"
	"encoding/json"
	"fmt"
	"maps"
	"net"
	"slices"
	"sort"
	"strings"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/netinfo"
	"github.com/chenhg5/linker/internal/profile"
)

// Network policies (profile.NetworkPolicy) switch the mode or lines by
// network. What a policy sets is an overlay on the person's own settings:
// it is never written to profile.yaml or state.json, so leaving the
// network brings back exactly what they had, and a choice made by hand on
// that network wins until the network changes.
//
// Locks: s.netMu guards only the snapshot, so Network() can be called
// with s.mu held (explain does). The order is always s.mu, then s.netMu.

// netOverlay is what the matching policy sets on top of the person's
// settings. Guarded by s.mu.
type netOverlay struct {
	policy string            // the matching policy's name; "" for none
	def    string            // its definition, to notice edits
	mode   string            // "" keeps the profile's mode
	sel    map[string]string // group -> member
	// hosts are the policy's DNS hosts, laid over dns.hosts (#607).
	hosts map[string]profile.HostValue
}

func policyDef(p *profile.NetworkPolicy) string {
	b, _ := json.Marshal(p)
	return string(b)
}

// overlayFor is the overlay for network n under profile p. When the same
// policy (unchanged) still matches, prev is kept, so what was chosen by
// hand on this network stays chosen.
func overlayFor(p *profile.Profile, n netinfo.Snapshot, known bool, prev netOverlay) netOverlay {
	if !known {
		return netOverlay{}
	}
	pol := p.PolicyFor(n)
	if pol == nil {
		return netOverlay{}
	}
	def := policyDef(pol)
	if prev.policy == pol.Name && prev.def == def {
		return prev
	}
	return netOverlay{policy: pol.Name, def: def, mode: pol.Mode, sel: maps.Clone(pol.Select), hosts: maps.Clone(pol.Hosts)}
}

// effectiveMode is the mode in force: the overlay's, else the profile's.
func (s *Service) effectiveMode(p *profile.Profile) string {
	if s.netOv.mode != "" {
		return s.netOv.mode
	}
	return p.Mode
}

// withOverlay returns p with the network policy's mode and DNS hosts and
// the live layers' rules (layers.go), for building and explaining. The
// policy's hosts win over dns.hosts and over modules' (layOver keeps a
// name dns.hosts already has). Callers hold s.mu.
func (s *Service) withOverlay(p *profile.Profile) *profile.Profile {
	m := s.effectiveMode(p)
	if m != p.Mode || len(s.netOv.hosts) > 0 {
		cp := *p
		cp.Mode = m
		if len(s.netOv.hosts) > 0 {
			cp.DNS.Hosts = (&profile.NetworkPolicy{Hosts: s.netOv.hosts}).WithHosts(p.DNS.Hosts)
		}
		p = &cp
	}
	return s.withLayers(p)
}

// overlaySelections adds the overlay's picks to sel, where the group
// still has that member.
func (s *Service) overlaySelections(r *profile.Resolved, sel map[string]string) {
	for g, m := range s.netOv.sel {
		if rg, ok := r.Group(g); ok && slices.Contains(rg.Members, m) {
			sel[g] = m
		}
	}
}

// usesSubnet reports whether any rule, also inside AND, OR and NOT, is a
// SUBNET rule: those compile against the current network, so a network
// change needs a reload.
func usesSubnet(p *profile.Profile) bool {
	found := false
	for _, line := range p.Rules {
		r, err := profile.ParseRule(line)
		if err != nil {
			continue
		}
		r.Walk(func(x profile.Rule) { found = found || strings.EqualFold(x.Type, "SUBNET") })
		if found {
			return true
		}
	}
	return false
}

// Network returns the network the computer is on, and whether it has been
// read yet. It takes only s.netMu, so callers may hold s.mu.
func (s *Service) Network() (netinfo.Snapshot, bool) {
	s.netMu.Lock()
	defer s.netMu.Unlock()
	return s.netSnap, s.netKnown
}

// readNetwork reads the current network (netinfo.Current; tests replace it).
func (s *Service) readNetwork(ctx context.Context) (netinfo.Snapshot, error) {
	if s.netRead != nil {
		return s.netRead(ctx)
	}
	return netinfo.Current(ctx)
}

// localKey is a cheap, permission-free summary of the interfaces and their
// addresses (no external tools): when it changes, the network may have.
func localKey() string {
	ifs, err := net.Interfaces()
	if err != nil {
		return ""
	}
	var parts []string
	for _, ifc := range ifs {
		if ifc.Flags&net.FlagUp == 0 || ifc.Flags&net.FlagLoopback != 0 {
			continue
		}
		as, _ := ifc.Addrs()
		for _, a := range as {
			parts = append(parts, ifc.Name+"="+a.String())
		}
	}
	sort.Strings(parts)
	return strings.Join(parts, ",")
}

// netWatch decides when to read the full network (see WatchNetwork).
type netWatch struct {
	last, pending string    // local key read last time, and a change seen once
	full          time.Time // last full read, monotonic
	wall          time.Time // last look, wall clock (counts time asleep)
	woke          bool      // the last step was the first after a sleep
}

// step takes one look (the local key, now) and reports whether to read the
// full network: once a change of local addresses has held for two looks;
// right after the computer wakes (the wall clock jumped while the
// monotonic one, which stops in sleep, did not), since it may have woken
// on another network that hands out the same address; and every minute.
func (w *netWatch) step(key string, now time.Time) bool {
	wall := now.Round(0)
	woke := !w.wall.IsZero() && wall.Sub(w.wall) > 15*time.Second
	w.wall, w.woke = wall, woke
	refresh := false
	switch {
	case woke:
		refresh = true
	case key != w.last && key != w.pending:
		w.pending = key // changed: look once more, it may still be settling
	case key != w.last && key == w.pending:
		refresh = true
	case now.Sub(w.full) >= time.Minute:
		refresh = true
	}
	if refresh {
		w.last, w.pending, w.full = key, "", now
	}
	return refresh
}

// WatchNetwork follows the network until ctx ends: it looks at the local
// addresses every 5 seconds (cheap, no external tools) and reads the full
// network (gateway, router, Wi-Fi) when netWatch.step says so. On a phone
// the app says when the network changed (NetworkChanged) instead: reading
// the local addresses takes a netlink socket, which Android refuses apps.
func (s *Service) WatchNetwork(ctx context.Context) {
	s.refreshNetwork(ctx)
	if s.mobile() {
		s.watchNetworkByApp(ctx)
		return
	}
	tick := time.NewTicker(5 * time.Second)
	defer tick.Stop()
	w := netWatch{last: localKey(), full: time.Now(), wall: time.Now().Round(0)}
	for {
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
			if w.step(localKey(), time.Now()) {
				s.refreshNetwork(ctx)
			}
			if w.woke {
				s.resetCoreNetwork("the computer woke from sleep")
			}
		}
	}
}

// watchNetworkByApp reads the network when the app reports a change, and
// every minute in case a report was missed.
func (s *Service) watchNetworkByApp(ctx context.Context) {
	tick := time.NewTicker(time.Minute)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-s.netChanged:
		case <-tick.C:
		}
		s.refreshNetwork(ctx)
	}
}

// NetworkChanged tells the daemon the network may have changed (the phone
// apps call it from the system's network callbacks): it reads the network
// again soon. It does not block.
func (s *Service) NetworkChanged() {
	select {
	case s.netChanged <- struct{}{}:
	default: // a read is already due
	}
}

// refreshNetwork reads the network and, when it changed, applies the
// policies and SUBNET rules to it.
func (s *Service) refreshNetwork(ctx context.Context) {
	n, err := s.readNetwork(ctx)
	if err != nil {
		return
	}
	s.setNetwork(n)
}

// setNetwork records n and reacts when the network changed.
func (s *Service) setNetwork(n netinfo.Snapshot) {
	s.netMu.Lock()
	changed := !s.netKnown || s.netSnap.Fingerprint() != n.Fingerprint()
	moved := s.netKnown && movedNetwork(s.netSnap, n)
	s.netSnap, s.netKnown = n, true
	s.netMu.Unlock()
	if !changed {
		return
	}
	s.mu.Lock()
	s.onNetworkLocked(n)
	s.rebindLocked(n)
	s.mu.Unlock()
	if moved {
		s.resetCoreNetwork("the network changed")
	}
}

// rebindAfterStart is how long after the core started a change of the
// default interface may still be one from before the start: WatchNetwork
// sees a change within two looks, 5 seconds apart.
const rebindAfterStart = 10 * time.Second

// needsRebind reports whether a core that started upFor ago, while the
// default route went through interface ran, has to start again now that it
// goes through now. An empty name (offline, or not read yet) is unknown,
// not another interface; the gateway, router and Wi-Fi do not matter, as
// they can be the same on both interfaces (#620).
func needsRebind(ran, now string, upFor time.Duration) bool {
	return ran != "" && now != "" && ran != now && upFor >= rebindAfterStart
}

// rebindLocked starts the core again when the default route moved to
// another interface (Wi-Fi to Ethernet) in enhanced mode on macOS. There
// the core binds its connections to the interface it holds for the default
// one. It follows changes itself, but has been seen to keep the old one,
// with every connection failing with "no route to host" until a restart
// (#620); ending open connections (resetCoreNetwork) does not change what
// it binds to. Callers hold s.mu.
func (s *Service) rebindLocked(n netinfo.Snapshot) {
	if !s.rebinds || !s.core.Running() || !s.effectiveProfile(s.prof).TUN || n.Interface == "" {
		return
	}
	s.resetMu.Lock()
	upFor := s.now().Sub(s.coreUpAt)
	s.resetMu.Unlock()
	if !needsRebind(s.runInterface, n.Interface, upFor) {
		// The start is the one that saw the change, or was offline.
		s.runInterface = n.Interface
		return
	}
	why := fmt.Sprintf("the default network interface changed from %s to %s", s.runInterface, n.Interface)
	if err := s.reloadLocked(why, true); err != nil {
		s.event("network", "%s; reload failed: %v", why, err)
	}
}

// movedNetwork reports whether b is another network than a: another
// interface, gateway, router or Wi-Fi network. New local addresses alone
// (an IPv6 privacy address rotating) are not a move. The router's MAC
// address (from the neighbour table, whose entry can expire and come
// back) and the Wi-Fi name (empty on macOS without location permission,
// or mid-roam) can each read empty for a while: an empty side is unknown,
// not another network.
func movedNetwork(a, b netinfo.Snapshot) bool {
	known := func(x, y string) bool { return x != "" && y != "" && x != y }
	return a.Interface != b.Interface || a.Gateway != b.Gateway || known(a.RouterMAC, b.RouterMAC) || known(a.SSID, b.SSID)
}

// Each reset ends every open connection, so resetCoreNetwork does at most
// one per resetEvery, and none within resetAfterStart of the core
// starting: a core that just started has no connections from before.
const (
	resetEvery      = 30 * time.Second
	resetAfterStart = 5 * time.Second
)

// resetDue reports whether a reset may run now, and if so records it.
func (s *Service) resetDue() bool {
	now := s.now()
	s.resetMu.Lock()
	defer s.resetMu.Unlock()
	if !s.coreUpAt.IsZero() && now.Sub(s.coreUpAt) < resetAfterStart {
		return false
	}
	if !s.lastReset.IsZero() && now.Sub(s.lastReset) < resetEvery {
		return false
	}
	s.lastReset = now
	return true
}

// resetCoreNetwork has the running core start afresh on the network:
// connections opened before a sleep, or on the network before, often
// hang on sockets that are gone until they time out, and DNS answers
// from there may not hold here. sing-box does this itself when the
// default interface changes and on Windows when it wakes; this covers a
// wake on macOS and Linux and a move to another network on the same
// interface (another Wi-Fi). Open connections end; apps reconnect.
func (s *Service) resetCoreNetwork(why string) {
	r, ok := s.core.(core.NetworkResetter)
	if !ok || !s.core.Running() || !s.resetDue() {
		return
	}
	if err := r.ResetNetwork(); err != nil {
		s.event("network", "%s; could not restart open connections: %v", why, err)
		return
	}
	s.event("network", "%s; open connections restarted", why)
}

// onNetworkLocked moves to the policy for network n: a change of lines is
// made live (no reload); a change of mode, or any change while SUBNET
// rules are in use, reloads once.
func (s *Service) onNetworkLocked(n netinfo.Snapshot) {
	old := s.netOv
	ov := overlayFor(s.prof, n, true, old)
	subnet := usesSubnet(s.prof)
	gateway := s.lanGatewayChanged() || s.lanAuthChanged() || s.lanSourcesChanged()
	device := s.runDeviceFallback != nil && s.runDeviceNetwork != s.deviceNetworkKey()
	if ov.policy == old.policy && ov.def == old.def && !subnet && !gateway && !device {
		return
	}
	oldMode := s.effectiveMode(s.prof)
	newMode := ov.mode
	if newMode == "" {
		newMode = s.prof.Mode
	}
	// The core answers hosts itself: a change of them needs a reload.
	hosts := !maps.EqualFunc(ov.hosts, old.hosts, slices.Equal)
	reload := s.core.Running() && (newMode != oldMode || hosts || subnet || gateway || device)
	if reload {
		// Capture the person's picks while the old overlay still says
		// which live picks are the policy's, not theirs.
		s.captureSelection()
	}
	s.netOv = ov
	if ov.policy != old.policy {
		if ov.policy != "" {
			s.eventCode("network", note(api.EvNetPolicy, describeOverlay(ov, old, s.prof), "name", ov.policy))
		} else {
			s.event("network", "%s", describeOverlay(ov, old, s.prof))
		}
	}
	if !s.core.Running() {
		return
	}
	if reload {
		why := "network changed"
		if ov.policy != "" {
			why = "network policy " + ov.policy
		}
		if err := s.reloadLocked(why, false); err != nil {
			s.event("network", "reload failed: %v", err)
		}
		return
	}
	s.moveSelectionsLocked(old, ov)
}

// moveSelectionsLocked switches select groups live from overlay old to
// ov: groups ov no longer sets go back to the person's own pick.
func (s *Service) moveSelectionsLocked(old, ov netOverlay) {
	want := map[string]string{}
	for g := range old.sel {
		if _, still := ov.sel[g]; !still {
			if m := s.st.Selected[g]; m != "" {
				want[g] = m
			} else if m := s.wantSel[g]; m != "" {
				want[g] = m
			}
		}
	}
	for g, m := range ov.sel {
		if old.sel[g] != m {
			want[g] = m
		}
	}
	for g, m := range want {
		if err := s.core.Select(g, m); err != nil {
			continue
		}
		s.closeConns(func(c core.Connection) bool { return through(g)(c) && !slices.Contains(c.Chain, m) })
	}
}

// reloadLocked restarts a running core with the current profile and
// overlay, keeping the lines picked by hand (captured first unless the
// caller already did).
func (s *Service) reloadLocked(summary string, capture bool) error {
	if capture {
		s.captureSelection()
	}
	_, _, cfg, err := s.build(s.prof)
	if err != nil {
		return err
	}
	if err := s.pickCore(s.prof); err != nil {
		return err
	}
	if err := s.startCore(cfg); err != nil {
		s.lastErr = err.Error()
		return err
	}
	s.reselect()
	s.speed.markDirty()
	s.event("reload", "%s; reloaded, so open connections restarted", summary)
	return nil
}

func describeOverlay(ov, old netOverlay, p *profile.Profile) string {
	if ov.policy == "" {
		return fmt.Sprintf("left the network of %q: back to your own settings", old.policy)
	}
	var parts []string
	if ov.mode != "" {
		parts = append(parts, "mode "+ov.mode)
	}
	gs := slices.Sorted(maps.Keys(ov.sel))
	for _, g := range gs {
		parts = append(parts, g+" → "+ov.sel[g])
	}
	if n := len(ov.hosts); n == 1 {
		parts = append(parts, "1 DNS host")
	} else if n > 1 {
		parts = append(parts, fmt.Sprintf("%d DNS hosts", n))
	}
	return fmt.Sprintf("on the network of %q: %s", ov.policy, strings.Join(parts, ", "))
}

// NetworkInfo is GET /v1/network.
func (s *Service) NetworkInfo() api.Network {
	s.mu.Lock()
	defer s.mu.Unlock()
	n, known := s.Network()
	out := api.Network{Network: n, Known: known, Policies: s.prof.NetworkPolicies, Policy: s.netOv.policy, Mode: s.netOv.mode, Select: s.netOv.sel, Hosts: s.netOv.hosts}
	if out.Policies == nil {
		out.Policies = []profile.NetworkPolicy{}
	}
	return out
}

// SetNetworkPolicy adds or replaces a policy by name, or removes one.
// Here fills the match with the current network's router (its MAC, else
// the gateway's IP).
func (s *Service) SetNetworkPolicy(req api.NetworkPolicyRequest) (api.Change, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	p := s.prof.Clone()
	if req.Remove != "" {
		i := slices.IndexFunc(p.NetworkPolicies, func(x profile.NetworkPolicy) bool { return x.Name == req.Remove })
		if i < 0 {
			return api.Change{}, errorf(api.CodeNotFound, "`linker network show` lists the policies", "no network policy %q", req.Remove)
		}
		p.NetworkPolicies = slices.Delete(p.NetworkPolicies, i, i+1)
		return s.apply(p, req.DryRun, sum(api.SumNetPolicyRemoved, "network policy %s removed", "name", req.Remove))
	}
	pol := req.Policy
	if req.Here {
		n, known := s.Network()
		switch {
		case !known || !n.Online():
			return api.Change{}, actFirst(errorf(api.CodeUnavailable, "connect to the network first, or pass the router or cidr yourself", "not on a network"))
		case n.RouterMAC != "":
			pol.Match.Router = append(pol.Match.Router, n.RouterMAC)
		case n.Gateway.IsValid():
			pol.Match.Gateway = append(pol.Match.Gateway, n.Gateway)
		default:
			return api.Change{}, actFirst(errorf(api.CodeUnavailable, "pass the router or cidr yourself", "this network's router could not be read"))
		}
	}
	i := slices.IndexFunc(p.NetworkPolicies, func(x profile.NetworkPolicy) bool { return x.Name == pol.Name })
	if i >= 0 {
		p.NetworkPolicies[i] = pol
	} else {
		p.NetworkPolicies = append(p.NetworkPolicies, pol)
	}
	return s.apply(p, req.DryRun, sum(api.SumNetPolicySet, "network policy %s set", "name", pol.Name))
}

// buildNetwork is the network for compile.Options.Network (SUBNET rules):
// nil until the network has been read. Called by build, under s.mu.
func (s *Service) buildNetwork() *netinfo.Snapshot {
	n, known := s.Network()
	if !known {
		return nil
	}
	return &n
}
