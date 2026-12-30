package profile

import (
	"fmt"
	"maps"
	"slices"
	"strings"

	"github.com/chenhg5/linker/internal/netinfo"
)

// NetworkPolicy changes the mode or lines while the computer is on a
// given network, like Surge's SSID policies: home Wi-Fi direct, the office
// through one line. The first policy whose Match matches applies; on any
// other network the profile's own mode and the lines picked by hand apply.
// A policy only overlays: it never rewrites the profile or the saved
// choices, and a choice made by hand on that network wins until the
// network changes.
type NetworkPolicy struct {
	Name  string          `yaml:"name" json:"name"`
	Match netinfo.Matcher `yaml:"match" json:"match"`
	// Mode is rule, global or direct; empty keeps the profile's.
	Mode string `yaml:"mode,omitempty" json:"mode,omitempty"`
	// Select picks a member of select groups, by group name.
	Select map[string]string `yaml:"select,omitempty" json:"select,omitempty"`
	// Hosts are DNS hosts (as dns.hosts: a name, *.domain or +.domain to
	// addresses or one domain) that apply on this network only, over
	// dns.hosts: a name in both answers with the policy's (#607).
	Hosts map[string]HostValue `yaml:"hosts,omitempty" json:"hosts,omitempty"`
	// Unknown keeps keys this version does not know, so saving a profile
	// written by a newer Linker does not drop them.
	Unknown map[string]any `yaml:",inline" json:"-"`
}

// validatePolicies checks network policies against the resolved groups.
// A pick of a member that is gone now (a line a subscription dropped) is
// not an error: it is listed in gone, and the group keeps its own choice.
func validatePolicies(ps []NetworkPolicy, groups []ResolvedGroup, names map[string]string) (errs []error, gone []GoneRef) {
	seen := map[string]bool{}
	for i, p := range ps {
		what := fmt.Sprintf("network_policies[%d]", i)
		if p.Name != "" {
			what = fmt.Sprintf("network policy %q", p.Name)
		}
		switch {
		case p.Name == "":
			errs = append(errs, fmt.Errorf("%s: needs a name", what))
		case seen[p.Name]:
			errs = append(errs, fmt.Errorf("%s: name used twice", what))
		}
		seen[p.Name] = true
		if p.Match.Empty() {
			errs = append(errs, fmt.Errorf("%s: match needs ssid, router, gateway, cidr or type", what))
		} else if err := p.Match.Validate(); err != nil {
			errs = append(errs, fmt.Errorf("%s: %w", what, err))
		}
		switch p.Mode {
		case "", ModeRule, ModeGlobal, ModeDirect:
		default:
			errs = append(errs, fmt.Errorf("%s: mode %q, want rule, global or direct", what, p.Mode))
		}
		if p.Mode == "" && len(p.Select) == 0 && len(p.Hosts) == 0 {
			errs = append(errs, fmt.Errorf("%s: set mode, select or hosts", what))
		}
		_, herrs := hostEntries(p.Hosts)
		for _, err := range herrs {
			// hostEntries speaks of dns.hosts; these are the policy's.
			errs = append(errs, fmt.Errorf("%s: %s", what, strings.TrimPrefix(err.Error(), "dns.")))
		}
		for g, m := range p.Select {
			i := slices.IndexFunc(groups, func(x ResolvedGroup) bool { return x.Name == g })
			switch {
			case i < 0:
				errs = append(errs, fmt.Errorf("%s: no group %q", what, g))
			case groups[i].Type != GroupSelect:
				errs = append(errs, fmt.Errorf("%s: group %q is %s; only select groups can be picked", what, g, groups[i].Type))
			case !slices.Contains(groups[i].Members, m):
				if _, ok := names[m]; ok {
					errs = append(errs, fmt.Errorf("%s: group %q has no member %q", what, g, m))
				} else {
					gone = append(gone, GoneRef{Where: "network_policy", Name: p.Name, Policy: m})
				}
			}
		}
	}
	return errs, gone
}

// PolicyFor returns the first policy matching the network, or nil. A
// condition that cannot be decided (a hidden Wi-Fi name) does not match.
func (p *Profile) PolicyFor(s netinfo.Snapshot) *NetworkPolicy {
	for i := range p.NetworkPolicies {
		if p.NetworkPolicies[i].Match.Eval(s) == netinfo.Match {
			return &p.NetworkPolicies[i]
		}
	}
	return nil
}

// WithHosts returns hosts with the policy's laid over them: a name in both
// answers with the policy's. hosts itself is not changed.
func (p *NetworkPolicy) WithHosts(hosts map[string]HostValue) map[string]HostValue {
	if p == nil || len(p.Hosts) == 0 {
		return hosts
	}
	out := maps.Clone(hosts)
	if out == nil {
		out = make(map[string]HostValue, len(p.Hosts))
	}
	maps.Copy(out, p.Hosts)
	return out
}
