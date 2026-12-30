package daemon

import (
	"fmt"
	"maps"
	"slices"
	"strings"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/profile"
)

// Chains lists the chained lines in profile order, with what each is
// missing now.
func (s *Service) Chains() (api.ChainList, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := api.ChainList{Chains: []api.Chain{}}
	r, err := s.resolve(s.prof)
	if err != nil {
		// Still list them as written, so they can be fixed.
		for _, c := range s.prof.ChainedLines {
			out.Chains = append(out.Chains, api.Chain{Name: c.Line(), Named: c.Name != "", Entry: c.Entry, Exit: c.Exit})
		}
		return out, nil
	}
	for _, c := range r.ChainStates {
		out.Chains = append(out.Chains, api.Chain{Name: c.Line, Named: c.Name != "", Entry: c.Entry, Exit: c.Exit, Missing: c.Missing, Why: c.Why})
	}
	return out, nil
}

// SetChain adds a chained line, or changes the one req.Old names. What
// names a chain whose name changes follows the new name. The entry and
// exit must exist now: a name that does not is refused as a typo.
func (s *Service) SetChain(req api.ChainSet) (api.Change, error) {
	c := profile.Chain{Name: strings.TrimSpace(req.Name), Entry: strings.TrimSpace(req.Entry), Exit: strings.TrimSpace(req.Exit)}
	if c.Entry == "" || c.Exit == "" {
		return api.Change{}, errorf(api.CodeBadRequest, "give --entry (a line, group or chain) and --exit (a line)", "a chain needs an entry and an exit")
	}
	if c.Name == profile.ChainName(c.Entry, c.Exit) {
		c.Name = "" // the default name: keep it following the hops
	}
	line := c.Line()
	s.mu.Lock()
	defer s.mu.Unlock()
	p := s.prof.Clone()
	renamed := map[string]string{}
	sm := sum(api.SumChainAdded, "chain %q added: %s → %s", "name", line, "entry", c.Entry, "exit", c.Exit)
	if req.Old == "" {
		if p.ChainIndex(line) >= 0 {
			return api.Change{}, reason(errorf(api.CodeInvalid, "give it another --name, or change that chain with --old", "there is already a chain %q", line), api.ReasonChainExists, "name", line)
		}
		p.ChainedLines = append(p.ChainedLines, c)
	} else {
		i := p.ChainIndex(req.Old)
		if i < 0 {
			return api.Change{}, reason(errorf(api.CodeNotFound, "`linker chain list` shows chains", "no chain %q", req.Old), api.ReasonChainNotFound, "name", req.Old)
		}
		if j := p.ChainIndex(line); j >= 0 && j != i {
			return api.Change{}, reason(errorf(api.CodeInvalid, "give it another --name", "there is already a chain %q", line), api.ReasonChainExists, "name", line)
		}
		c.Unknown = p.ChainedLines[i].Unknown
		p.ChainedLines[i] = c
		if line != req.Old {
			renamed[req.Old] = line // renameRefs adds chains renamed with it
			renameRefs(p, renamed)
		}
		sm = sum(api.SumChainChanged, "chain %q: %s → %s", "name", line, "entry", c.Entry, "exit", c.Exit)
	}
	if _, err := s.resolve(p); err != nil {
		return api.Change{}, errorf(api.CodeInvalid, "the entry is a line, group or chain; the exit is a line (`linker node list`)", "%v", err)
	}
	if req.Old == "" {
		// A new chain is a line to choose at once, as imported lines are
		// (#602): it joins the main group, which Home and the Lines page
		// show. Not when that would be a loop (the entry is that group,
		// or leads to it).
		g := p.MainGroup()
		for i := range p.Groups {
			if p.Groups[i].Name != g || slices.Contains(p.Groups[i].Proxies, line) {
				continue
			}
			q := p.Clone()
			q.Groups[i].Proxies = append(q.Groups[i].Proxies, line)
			if _, err := s.resolve(q); err == nil {
				p = q
				sm = sum(api.SumChainAddedTo, "chain %q added: %s → %s, in group %s", "name", line, "entry", c.Entry, "exit", c.Exit, "group", g)
			}
		}
	}
	if err := s.chainNamesFree(p); err != nil {
		return api.Change{}, err
	}
	s.goneRenames = renamed
	ch, err := s.apply(p, req.DryRun, sm)
	s.goneRenames = nil
	if err == nil && len(renamed) > 0 && !req.DryRun {
		s.renameSelections(renamed)
	}
	return ch, err
}

// RemoveChain removes a chained line. Groups that list it lose it, as
// with a removed line; anything else that names it (a rule, a listener,
// the global policy, a via, another chain, a network policy) has to be
// changed first.
func (s *Service) RemoveChain(req api.ChainRemove) (api.Change, error) {
	return s.ChangeProfileWithBackup(sum(api.SumChainRemoved, "chain %s removed", "name", req.Name), req.DryRun, func(p *profile.Profile) error {
		i := p.ChainIndex(req.Name)
		if i < 0 {
			return reason(errorf(api.CodeNotFound, "`linker chain list` shows chains", "no chain %q", req.Name), api.ReasonChainNotFound, "name", req.Name)
		}
		var refs []string
		for _, w := range nodeRefs(p, req.Name) {
			if !strings.HasPrefix(w, "group ") && w != "nickname" {
				refs = append(refs, w)
			}
		}
		if len(refs) > 0 {
			e := errorf(api.CodeInvalid, "change or remove these first", "chain %q is still in use (%d reference(s))", req.Name, len(refs))
			e.Details = refs
			return reason(e, api.ReasonChainInUse, "name", req.Name, "count", len(refs))
		}
		p.ChainedLines = slices.Delete(p.ChainedLines, i, i+1)
		if len(p.ChainedLines) == 0 {
			p.ChainedLines = nil
		}
		for g := range p.Groups {
			p.Groups[g].Proxies = slices.DeleteFunc(p.Groups[g].Proxies, func(m string) bool { return m == req.Name })
		}
		delete(p.Nicknames, req.Name)
		return nil
	})
}

// chainRefs lists the chains in p that use name as their entry or exit.
func chainRefs(p *profile.Profile, name string) []string {
	var out []string
	for _, c := range p.ChainedLines {
		switch name {
		case c.Entry:
			out = append(out, fmt.Sprintf("chain %s (entry)", c.Line()))
		case c.Exit:
			out = append(out, fmt.Sprintf("chain %s (exit)", c.Line()))
		}
	}
	return out
}

// chainNamesFree refuses p when a chain in it has a name that is not a
// chain's now but a line's or a group's: the chain would take the name
// over (a subscription's line yields to a chain, as "<sub>/<name>"), and
// with it what names it. Only a line a subscription brings later yields.
// Callers hold s.mu.
func (s *Service) chainNamesFree(p *profile.Profile) error {
	cur, err := s.resolve(s.prof)
	if err != nil {
		return nil // the change is checked on its own
	}
	was := map[string]bool{}
	for _, c := range cur.ChainStates {
		was[c.Line] = true
	}
	for _, c := range p.ChainedLines {
		line := c.Line()
		if was[line] {
			continue
		}
		if _, ok := cur.Node(line); ok {
			return reason(errorf(api.CodeInvalid, "give the chain another --name", "%q is a line", line), api.ReasonChainExists, "name", line)
		}
		if slices.ContainsFunc(cur.Groups, func(g profile.ResolvedGroup) bool { return g.Name == line }) {
			return reason(errorf(api.CodeInvalid, "give the chain another --name", "%q is a group", line), api.ReasonChainExists, "name", line)
		}
	}
	return nil
}

// renameChainHops points chains at renamed lines and groups. Each chain's
// entry and exit are mapped once, from what they were: renamed holds old
// names, so {A: B, B: A} swaps and {JP 1: JP 2, JP 2: JP 3} moves JP 1 to
// JP 2 only. An unnamed chain is named after its hops, so its name
// changes with them: renamed gets that change too, for what names the
// chain, and a chain whose entry is that chain follows it.
func renameChainHops(p *profile.Profile, renamed map[string]string) {
	given := maps.Clone(renamed)
	orig := slices.Clone(p.ChainedLines)
	for i := range p.ChainedLines {
		c := &p.ChainedLines[i]
		if n, ok := given[orig[i].Entry]; ok {
			c.Entry = n
		}
		if n, ok := given[orig[i].Exit]; ok {
			c.Exit = n
		}
	}
	// Chains renamed by their hops (old line -> new line), followed by the
	// chains whose entry they are, until none changes.
	chainRen := map[string]string{}
	for range len(p.ChainedLines) + 1 {
		changed := false
		for i := range p.ChainedLines {
			c := &p.ChainedLines[i]
			if _, mapped := given[orig[i].Entry]; !mapped {
				if n, ok := chainRen[orig[i].Entry]; ok && c.Entry != n {
					c.Entry = n
				}
			}
			if old, line := orig[i].Line(), c.Line(); line != old && chainRen[old] != line {
				chainRen[old], changed = line, true
			}
		}
		if !changed {
			break
		}
	}
	for old, line := range chainRen {
		if _, ok := given[old]; !ok {
			renamed[old] = line
		}
	}
}
