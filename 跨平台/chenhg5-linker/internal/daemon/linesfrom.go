package daemon

import (
	"slices"
	"strings"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/profile"
)

// SetLinesFrom sets the current subscription: the main group and its
// automatic group then take lines from that source only. If the main
// group's line is not one of them, it moves to the source's fastest line
// (the first when none was tested).
func (s *Service) SetLinesFrom(req api.LinesFromRequest) (api.Change, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	src := strings.TrimSpace(req.Source)
	if src == "all" {
		src = ""
	}
	name := strings.TrimPrefix(src, profile.LinesFromSubscription)
	switch {
	case src == "" || src == profile.LinesFromProfile:
	case strings.HasPrefix(src, profile.LinesFromSubscription) && slices.ContainsFunc(s.prof.Subscriptions, func(x profile.Subscription) bool { return x.Name == name }):
	default:
		return api.Change{}, errorf(api.CodeNotFound, "use all, profile or subscription:<name> (`linker sub list` shows subscriptions)", "no source %q", req.Source)
	}
	p := s.prof.Clone()
	p.LinesFrom = src
	r, err := s.resolve(p)
	if err != nil {
		return api.Change{}, errorf(api.CodeInvalid, "", "%v", err)
	}
	main := p.MainGroup()
	moved := ""
	if g, ok := r.Group(main); ok && g.Type == profile.GroupSelect {
		if cur := s.st.Selected[main]; cur != "" && !slices.Contains(g.Members, cur) {
			moved = s.fastestLine(g.Members, r.Sources)
		}
	}
	var sm summary
	switch {
	case src == "":
		sm = sum(api.SumLinesAll, "lines from every source")
	case src == profile.LinesFromProfile && moved == "":
		sm = sum(api.SumLinesManual, "only the lines added by hand")
	case src == profile.LinesFromProfile:
		sm = sum(api.SumLinesManualMoved, "only the lines added by hand; now using %s", "node", moved)
	case moved == "":
		sm = sum(api.SumLinesSub, "only the lines of subscription %s", "name", name)
	default:
		sm = sum(api.SumLinesSubMoved, "only the lines of subscription %s; now using %s", "name", name, "node", moved)
	}
	if req.DryRun || moved == "" {
		return s.apply(p, req.DryRun, sm)
	}
	// The new line is chosen before the core restarts, so it starts on it.
	if s.st.Selected == nil {
		s.st.Selected = map[string]string{}
	}
	prev, had := s.st.Selected[main]
	s.st.Selected[main] = moved
	ch, err := s.apply(p, false, sm)
	if err != nil {
		if had {
			s.st.Selected[main] = prev
		} else {
			delete(s.st.Selected, main)
		}
		return ch, err
	}
	s.saveState()
	if s.core.Running() {
		_ = s.core.Select(main, moved)
	}
	return ch, nil
}

// fastestLine is the node among members with the lowest measured latency,
// else the first node; "" when there is none.
func (s *Service) fastestLine(members []string, sources map[string]string) string {
	delays := s.delays.fresh(time.Now())
	best, bestMS, first := "", 0, ""
	for _, m := range members {
		if _, node := sources[m]; !node {
			continue
		}
		if first == "" {
			first = m
		}
		if d, ok := delays[m]; ok && d.Error == "" && d.MS > 0 && (best == "" || d.MS < bestMS) {
			best, bestMS = m, d.MS
		}
	}
	if best != "" {
		return best
	}
	return first
}

// lineSources lists the sources of lines for Status: the lines added by
// hand (when there are any) and every subscription.
func lineSources(p *profile.Profile, r *profile.Resolved) []api.LineSource {
	count := map[string]int{}
	for _, src := range r.Sources {
		count[src]++
	}
	var out []api.LineSource
	if count[profile.LinesFromProfile] > 0 {
		out = append(out, api.LineSource{ID: profile.LinesFromProfile, Lines: count[profile.LinesFromProfile]})
	}
	for _, sub := range p.Subscriptions {
		id := profile.LinesFromSubscription + sub.Name
		out = append(out, api.LineSource{ID: id, Name: sub.Name, Lines: count[id]})
	}
	return out
}
