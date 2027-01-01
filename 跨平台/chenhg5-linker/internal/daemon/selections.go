package daemon

import (
	"maps"
	"slices"

	"github.com/chenhg5/linker/internal/profile"
)

// pruneSelections drops saved choices of groups that are gone, and moves
// those of a group the change being applied renames (goneRenames) to its
// new name. old is the profile p replaces (nil when Linker starts) and r is
// p as built (nil when it is not yet). It reports whether anything changed.
//
// Only the group decides: a choice whose line is missing is kept, since a
// subscription's lines can be gone for one failed update. So are choices
// for groups that are only out of use for now: an override's that is off,
// and, as their names are not known until its rules are read, any the
// profile never had while a subscription brings groups. Callers hold s.mu.
func (s *Service) pruneSelections(old, p *profile.Profile, r *profile.Resolved) bool {
	own, had := ownGroups(p), map[string]string{}
	if old != nil {
		had = ownGroups(old)
	}
	have := maps.Clone(own)
	if r != nil {
		for _, g := range r.Groups {
			have[g.Name] = g.Type
		}
	}
	for _, l := range s.st.Layers {
		for _, g := range l.Groups {
			have[g.Name] = g.Type
		}
	}
	subGroups := slices.ContainsFunc(s.st.Modules, func(m moduleMeta) bool { return m.Sub != "" })
	changed := false
	for g, m := range s.st.Selected {
		_, was := had[g]
		_, is := own[g]
		if to, ok := s.goneRenames[g]; ok && was && !is {
			delete(s.st.Selected, g)
			if own[to] == profile.GroupSelect {
				s.st.Selected[to] = m
			}
			changed = true
			continue
		}
		if _, ok := have[g]; ok || subGroups && !was {
			continue
		}
		delete(s.st.Selected, g)
		changed = true
	}
	return changed
}

// ownGroups are the types, by name, of the groups p itself has: its own
// and those its overrides add, in use or not.
func ownGroups(p *profile.Profile) map[string]string {
	out := map[string]string{}
	for _, o := range p.Overrides {
		if o.Groups != nil {
			for _, g := range slices.Concat(o.Groups.Prepend, o.Groups.Append) {
				out[g.Name] = g.Type
			}
		}
	}
	for _, g := range p.Groups {
		out[g.Name] = g.Type
	}
	return out
}
