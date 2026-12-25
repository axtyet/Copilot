package daemon

import (
	"slices"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/profile"
)

// The main group (mainGroupOf) is the one the app's location choice
// controls. Right after the first lines arrive (an import, a new
// subscription, a Clash config) it still points at DIRECT, so turning
// Linker on would send everything direct. autoPick chooses a line once,
// in that case only: never over a choice someone made, and never again
// after speed tests.

// lines are a group's members that go somewhere: not DIRECT or REJECT.
func lines(g profile.ResolvedGroup) []string {
	return slices.DeleteFunc(slices.Clone(g.Members), func(m string) bool {
		return m == profile.PolicyDirect || m == profile.PolicyReject
	})
}

// autoPick selects a line in the main group when before had none and the
// current profile has some, and the group is on DIRECT (or nothing).
// It prefers the group's automatic member (a url-test group, "Fastest"),
// else the first line. Callers hold s.mu and call it after a successful,
// applied change.
func (s *Service) autoPick(before *profile.Profile, why string) *api.Selection {
	rb, err := s.resolve(before)
	if err != nil {
		return nil
	}
	if g, ok := rb.Group(mainGroupOf(before)); ok && len(lines(g)) > 0 {
		return nil // it had lines already: the choice is the person's
	}
	r, err := s.resolve(s.prof)
	if err != nil {
		return nil
	}
	g, ok := r.Group(mainGroupOf(s.prof))
	if !ok {
		return nil
	}
	cand := lines(g)
	if len(cand) == 0 {
		return nil
	}
	if cur := s.st.Selected[g.Name]; cur != "" && cur != profile.PolicyDirect {
		return nil
	}
	pick := cand[0]
	for _, m := range cand {
		if mg, ok := r.Group(m); ok && mg.Type == profile.GroupURLTest {
			pick = m
			break
		}
	}
	if s.st.Selected == nil {
		s.st.Selected = map[string]string{}
	}
	s.st.Selected[g.Name] = pick
	if s.wantSel != nil {
		s.wantSel[g.Name] = pick
	}
	s.saveState()
	if s.core.Running() {
		_ = s.core.Select(g.Name, pick)
	}
	s.event("select", "%s → %s (picked automatically: %s; it was on DIRECT with no lines)", g.Name, pick, why)
	return &api.Selection{Group: g.Name, Member: pick}
}
