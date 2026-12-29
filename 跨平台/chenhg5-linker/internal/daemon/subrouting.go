package daemon

import (
	"fmt"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/profile"
)

// A subscription with rules_and_groups brings the policy groups, rules and
// rule lists of the Clash config it serves (cached with its lines, see
// subCache.Routing). They are a module of the module list (moduleMeta.Sub):
// on and off, and moved, like any module, but their content follows each
// update of the subscription, and they go when the subscription or its
// rules_and_groups does. Their groups exist only while the profile is
// built (layers): the person's own group of a name wins, which is how a
// group they edit is detached (SetGroup saves a copy).

// subModuleName is the module name for subscription sub: its own, or with
// " 2", " 3", ... when a module has it. Callers hold s.mu.
func (s *Service) subModuleName(sub string) string {
	name := sub
	for n := 2; slices.ContainsFunc(s.st.Modules, func(m moduleMeta) bool { return m.Name == name }); n++ {
		name = sub + " " + strconv.Itoa(n)
	}
	return name
}

// syncSubModules makes the module list hold one module for each
// subscription of p that brings rules and groups (and whose cache has
// them), and no other subscription module. It says whether it changed the
// list. Callers hold s.mu.
func (s *Service) syncSubModules(p *profile.Profile) bool {
	// A module stays while its subscription brings rules and groups, even
	// when the last download had none (it is on and placed as the person
	// left it when they come back); one is added when they first come.
	want := map[string]bool{}
	for _, sub := range p.Subscriptions {
		if !sub.RulesAndGroups {
			continue
		}
		if s.loadSub(sub.Name).Routing != nil || slices.ContainsFunc(s.st.Modules, func(m moduleMeta) bool { return m.Sub == sub.Name }) {
			want[sub.Name] = true
		}
	}
	changed := false
	have := map[string]bool{}
	s.st.Modules = slices.DeleteFunc(s.st.Modules, func(m moduleMeta) bool {
		if m.Sub == "" {
			return false
		}
		if !want[m.Sub] || have[m.Sub] {
			changed = true
			return true
		}
		have[m.Sub] = true
		return false
	})
	for _, sub := range p.Subscriptions {
		if !want[sub.Name] || have[sub.Name] {
			continue
		}
		now := time.Now().UTC()
		s.st.Modules = append(s.st.Modules, moduleMeta{Name: s.subModuleName(sub.Name), Sub: sub.Name, Enabled: true,
			Description: "Rules and policy groups from subscription " + sub.Name, Added: now, Updated: now})
		have[sub.Name] = true
		changed = true
	}
	return changed
}

// renameSubModule follows a subscription's new name. Callers hold s.mu.
func (s *Service) renameSubModule(old, name string) {
	for i, m := range s.st.Modules {
		if m.Sub == old {
			s.st.Modules[i].Sub = name
			s.st.Modules[i].Description = "Rules and policy groups from subscription " + name
		}
	}
}

// subRouter builds the subscription modules of one build, in list order:
// a group name one subscription takes, the next cannot.
type subRouter struct {
	s     *Service
	p     *profile.Profile
	r     *profile.Resolved // p resolved; nil until needed
	yours map[string]bool
	taken map[string]bool
	sets  []profile.RuleSet
	// groups are the subscriptions' groups as laid over, with their
	// subscription; detached are the person's groups that have the name
	// of one (theirs is used: an edited copy), by name.
	groups   []api.SubscriptionGroup
	detached map[string]string
}

// first says which group names the subscriptions with rules and groups
// added before sub bring, on or off (SubRoutingInput.First). Callers hold
// s.mu.
func (sr *subRouter) first(sub string) func(string) bool {
	mods := slices.Clone(sr.s.st.Modules)
	mods = slices.DeleteFunc(mods, func(m moduleMeta) bool { return m.Sub == "" })
	slices.SortStableFunc(mods, func(a, b moduleMeta) int {
		if c := a.Added.Compare(b.Added); c != 0 {
			return c
		}
		return strings.Compare(a.Sub, b.Sub)
	})
	names := map[string]bool{}
	for _, m := range mods {
		if m.Sub == sub {
			break
		}
		if c := sr.s.loadSub(m.Sub).Routing; c != nil {
			for _, g := range c.ProxyGroups {
				if g["name"] != nil {
					names[strings.TrimSpace(fmt.Sprint(g["name"]))] = true
				}
			}
		}
	}
	return func(n string) bool { return names[n] }
}

func (s *Service) newSubRouter(p *profile.Profile) *subRouter {
	return &subRouter{s: s, p: p, taken: map[string]bool{}, detached: map[string]string{}}
}

// routing converts subscription sub's routing for p.
func (sr *subRouter) routing(sub profile.Subscription) (profile.SubRouting, bool) {
	c := sr.s.loadSub(sub.Name).Routing
	if c == nil {
		return profile.SubRouting{}, false
	}
	if sr.r == nil {
		r, err := sr.s.resolve(sr.p)
		if err != nil {
			return profile.SubRouting{}, false
		}
		sr.r = r
		sr.yours = map[string]bool{}
		for _, g := range sr.p.Groups {
			sr.yours[g.Name] = true
		}
		for _, n := range r.Nodes {
			sr.yours[n.Name] = true
		}
	}
	out := profile.SubscriptionRouting(c, profile.SubRoutingInput{
		Sub:    sub,
		Lines:  sr.r.SubLines[sub.Name],
		Yours:  func(n string) bool { return sr.yours[n] },
		Others: func(n string) bool { return sr.taken[n] },
		First:  sr.first(sub.Name),
		RuleSet: func(n string) (profile.RuleSet, bool) {
			i := slices.IndexFunc(sr.p.RuleSets, func(rs profile.RuleSet) bool { return rs.Name == n })
			if i < 0 {
				return profile.RuleSet{}, false
			}
			return sr.p.RuleSets[i], true
		},
		// The lists the subscriptions before this one bring: one name is
		// one list (the core's rule sets are named by it).
		OtherSet: func(n string) (profile.RuleSet, bool) {
			i := slices.IndexFunc(sr.sets, func(rs profile.RuleSet) bool { return rs.Name == n })
			if i < 0 {
				return profile.RuleSet{}, false
			}
			return sr.sets[i], true
		},
	})
	return out, true
}

// layer is subscription module m as a layer: its rules go through
// moduleLayer (a policy that is neither its groups, the profile's, a line,
// DIRECT nor REJECT goes where m.Via says), with its groups and rule
// lists.
func (sr *subRouter) layer(m moduleMeta) (layer, modView, bool) {
	i := slices.IndexFunc(sr.p.Subscriptions, func(x profile.Subscription) bool { return x.Name == m.Sub })
	if i < 0 {
		return layer{}, modView{}, false
	}
	out, ok := sr.routing(sr.p.Subscriptions[i])
	if !ok {
		return layer{}, modView{}, false
	}
	with := sr.p.Clone()
	with.Groups = append(with.Groups, out.Groups...)
	for _, rs := range out.RuleSets {
		if !slices.ContainsFunc(with.RuleSets, func(x profile.RuleSet) bool { return x.Name == rs.Name }) {
			with.RuleSets = append(with.RuleSets, rs)
		}
	}
	l, v := sr.s.moduleLayer(with, m, &profile.Module{Rules: out.Rules})
	l.Groups = append(slices.Clone(out.Groups), l.Groups...)
	l.RuleSets = out.RuleSets
	v.skipped = out.Skipped
	for _, g := range out.Groups {
		sr.taken[g.Name] = true
		sr.groups = append(sr.groups, api.SubscriptionGroup{Subscription: m.Sub, Group: g})
	}
	for _, sk := range out.Skipped {
		if sk.Code == "group_name_taken" && slices.ContainsFunc(sr.p.Groups, func(g profile.Group) bool { return g.Name == sk.Key }) {
			sr.detached[sk.Key] = m.Sub
		}
	}
	sr.sets = append(sr.sets, out.RuleSets...)
	return l, v, true
}

// downloadSets are the rule lists Linker keeps copies of: p's (with the
// AS lists its rules name) and those the subscriptions bring. Callers hold
// s.mu.
func (s *Service) downloadSets(p *profile.Profile) []profile.RuleSet {
	out := p.DownloadRuleSets()
	for _, rs := range s.subSets {
		if !slices.ContainsFunc(out, func(x profile.RuleSet) bool { return x.Name == rs.Name }) {
			out = append(out, rs)
		}
	}
	return out
}

// subModuleErr refuses an operation on subscription module m.
func subModuleErr(m moduleMeta, how string) error {
	return actFirst(errorf(api.CodeBadRequest, "module "+m.Name+" "+how, "module %q holds the rules and groups of subscription %q", m.Name, m.Sub))
}

// subModuleInfo is subscription module m as GET /v1/modules shows it.
// Callers hold s.mu.
func (s *Service) subModuleInfo(m moduleMeta) api.ModuleInfo {
	c := s.loadSub(m.Sub)
	info := api.ModuleInfo{Name: m.Name, Description: m.Description, Source: api.ModuleSourceSubscription, Subscription: m.Sub,
		Enabled: m.Enabled, Via: m.Via, Rules: []string{}, Added: m.Added, Updated: c.UpdatedAt, LastError: c.LastError}
	if why := s.subOut[m.Name]; why != "" && info.LastError == "" {
		info.LastError = "left out: the core refused these rules and groups (" + why + ")"
	}
	if info.Via == "" {
		info.Via = "proxy"
	}
	v, ok := s.modView[m.Name]
	if !ok { // off: how its rules would be used
		_, v, _ = s.newSubRouter(s.withOverlayMode(s.prof)).layer(m)
	}
	info.Rules, info.LeftOut, info.Skipped = v.lines, v.leftOut, v.skipped
	if info.Rules == nil {
		info.Rules = []string{}
	}
	return info
}

// subGroupOf is the subscription whose rules and groups group name comes
// from, as of the last build ("" for the person's own). Callers hold s.mu.
func (s *Service) subGroupOf(name string) string {
	for _, g := range s.subGroups {
		if g.Group.Name == name {
			return g.Subscription
		}
	}
	return ""
}

// layered is the profile as built: the mode's overlay, overrides and
// layers (temporary rules, modules, subscriptions' rules and groups) over
// it. Callers hold s.mu.
func (s *Service) layered() *profile.Profile { return s.withLayers(s.withOverlayMode(s.prof)) }
