package daemon

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/profile"
)

// Which rules are the person's own: an import of a whole configuration
// replaces the rules, and used to take the person's with it. Linker
// remembers, beside the profile, which lines imports brought, as short
// hashes; a rule that no import brought is the person's.

const (
	importedRulesFile = "imported-rules.json"
	// importsKept is how many imports are remembered: as many as there are
	// recovery points, so going back to one still tells the rules apart.
	importsKept = 10
)

// importedRules is the file. A missing one means Linker cannot tell: the
// profile may come from an import made before Linker kept this.
type importedRules struct {
	Imports int            `json:"imports"` // how many so far
	Rules   map[string]int `json:"rules"`   // hash of a line -> the last import that brought it
}

func ruleHash(line string) string {
	line = strings.TrimSpace(line)
	if r, err := profile.ParseRule(line); err == nil {
		line = r.Line
	}
	h := sha256.Sum256([]byte(line))
	return base64.RawURLEncoding.EncodeToString(h[:9])
}

func (s *Service) importedRulesPath() string { return filepath.Join(s.home, importedRulesFile) }

func (s *Service) loadImportedRules() {
	b, err := os.ReadFile(s.importedRulesPath())
	if err != nil {
		return
	}
	var r importedRules
	if json.Unmarshal(b, &r) != nil {
		return
	}
	if r.Rules == nil {
		r.Rules = map[string]int{}
	}
	s.imported = &r
}

// setImportedRules keeps r (nil: Linker cannot tell). Callers hold s.mu.
func (s *Service) setImportedRules(r *importedRules) {
	s.imported = r
	if s.home == "" {
		return
	}
	if r == nil {
		_ = os.Remove(s.importedRulesPath())
		return
	}
	b, _ := json.Marshal(r)
	tmp := s.importedRulesPath() + ".tmp"
	if os.WriteFile(tmp, b, 0o600) == nil {
		_ = replaceFile(tmp, s.importedRulesPath())
	}
}

// isStarterRule: a line new profiles start with, not the person's.
func isStarterRule(line string) bool { return slices.Contains(profile.StarterRules(), line) }

// ownRule reports whether line is a rule the person added. Only when
// Linker can tell (s.imported). Callers hold s.mu.
func (s *Service) ownRule(line string) bool {
	if s.imported == nil {
		return false
	}
	r, err := profile.ParseRule(line)
	if err != nil || r.Type == profile.RuleMatch || isStarterRule(r.Line) {
		return false
	}
	_, brought := s.imported.Rules[ruleHash(line)]
	return !brought
}

// rulesChanged follows a change of the rules other than an import or a
// restore. A line that is new is the person's, also when an import once
// brought the same one. A line that only names its policy anew because that
// was renamed stays what it was. Callers hold s.mu, with s.prof still the
// profile before the change.
func (s *Service) rulesChanged(p *profile.Profile) {
	old := s.prof.Rules
	if s.imported == nil || slices.Equal(old, p.Rules) {
		return
	}
	had := map[string]bool{}
	for _, line := range old {
		had[line] = true
	}
	var names map[string]bool // the policies there are now, read when needed
	exists := func(policy string) bool {
		if names == nil {
			names = map[string]bool{profile.PolicyDirect: true, profile.PolicyReject: true}
			groups, nodes := s.policyNames(p)
			for _, n := range append(groups, nodes...) {
				names[n] = true
			}
		}
		return names[policy]
	}
	next := &importedRules{Imports: s.imported.Imports, Rules: map[string]int{}}
	for h, n := range s.imported.Rules {
		next.Rules[h] = n
	}
	changed := false
	for i, line := range p.Rules {
		if had[line] {
			continue
		}
		if len(old) == len(p.Rules) {
			if n, ok := s.imported.Rules[ruleHash(old[i])]; ok {
				a, errA := profile.ParseRule(old[i])
				b, errB := profile.ParseRule(line)
				if errA == nil && errB == nil && replacePolicy(a.Line, a.Policy, b.Policy) == b.Line && !exists(a.Policy) {
					next.Rules[ruleHash(line)] = n
					changed = true
					continue
				}
			}
		}
		if h := ruleHash(line); next.Rules[h] != 0 {
			delete(next.Rules, h)
			changed = true
		}
	}
	if changed {
		s.setImportedRules(next)
	}
}

// ownRules is what an import does with the rules the person added.
type ownRules struct {
	list  []api.OwnRule
	known bool // Linker can tell which are theirs
	kept  bool
	lines []string // those kept, as they are in the new profile
}

// keepOwnRules finds the person's rules in cur, the profile an import
// replaces, and unless told not to puts them above the rules of p, the
// profile that takes its place. keep nil: kept when Linker can tell which
// are theirs. When it cannot, the rules p does not have are listed for the
// person to choose, and only kept when asked. Callers hold s.mu.
func (s *Service) keepOwnRules(cur, p *profile.Profile, keep *bool) ownRules {
	out := ownRules{known: s.imported != nil}
	out.kept = out.known
	if keep != nil {
		out.kept = *keep
	}
	brought := map[string]bool{}
	for _, line := range p.Rules {
		brought[ruleHash(line)] = true
	}
	var mine []profile.Rule
	for _, line := range cur.Rules {
		r, err := profile.ParseRule(line)
		if err != nil || r.Type == profile.RuleMatch || isStarterRule(r.Line) {
			continue
		}
		if out.known && s.ownRule(line) || !out.known && !brought[ruleHash(line)] {
			mine = append(mine, r)
		}
	}
	if len(mine) == 0 {
		return out
	}
	// Tried on a copy: a preview without them must not carry their groups.
	// The first go finds those that cannot be kept; the second brings only
	// what the others name.
	problems := make([]*lack, len(mine))
	fit := s.ruleFitter(cur, p.Clone())
	for i, r := range mine {
		_, problems[i] = fit(r)
	}
	q := p.Clone()
	fit = s.ruleFitter(cur, q)
	var lines []string
	for i, r := range mine {
		line, problem := "", problems[i]
		if problem == nil {
			line, problem = fit(r)
		}
		o := api.OwnRule{Rule: r.Line}
		if problem != nil {
			o.Problem, o.Missing = problem.text, problem.name
		} else {
			lines = append(lines, line)
			if line != r.Line {
				o.Becomes = line
			}
		}
		out.list = append(out.list, o)
	}
	if !out.kept {
		return out
	}
	*p = *q
	out.lines = lines
	theirs := map[string]bool{}
	for _, line := range lines {
		theirs[ruleHash(line)] = true
	}
	rest := slices.DeleteFunc(slices.Clone(p.Rules), func(line string) bool { return theirs[ruleHash(line)] })
	// Device rules come first, whoever wrote them.
	m, n := deviceRun(lines), deviceRun(rest)
	p.Rules = slices.Concat(lines[:m], rest[:n], lines[m:], rest[n:])
	return out
}

// lack is what a rule names that the configuration does not have.
type lack struct{ name, text string }

func lacks(name, format string) *lack { return &lack{name, fmt.Sprintf(format, name)} }

// ruleFitter returns a function that makes a rule of cur work in p: it
// answers the line to add, or why it cannot be kept. What the rule names
// and p lacks comes along from cur: the group it goes to with the members p
// has, a rule list, a sub-rule table. The main group follows to p's.
func (s *Service) ruleFitter(cur, p *profile.Profile) func(profile.Rule) (string, *lack) {
	groups, nodes := s.policyNames(p)
	has := map[string]bool{profile.PolicyDirect: true, profile.PolicyReject: true}
	for _, n := range append(groups, nodes...) {
		has[n] = true
	}
	gone := s.goneLines() // already without their line: they stay as they are
	policies := map[string]string{}
	var policy func(name string) (string, bool)
	policy = func(name string) (string, bool) {
		if has[name] {
			return name, true
		}
		if to, ok := policies[name]; ok {
			return to, to != ""
		}
		policies[name] = "" // groups may name each other
		to := bringGroup(cur, p, name, has, policy)
		if _, ok := gone[name]; to == "" && ok {
			to = name
		}
		policies[name] = to
		return to, to != ""
	}
	var parts func(r profile.Rule) *lack
	table := func(name string) *lack {
		if _, ok := p.SubRules[name]; ok {
			return nil
		}
		lines, ok := cur.SubRules[name]
		if !ok {
			return lacks(name, "the sub-rule table %s is not in the configuration")
		}
		if p.SubRules == nil {
			p.SubRules = map[string][]string{}
		}
		p.SubRules[name] = nil // tables may enter each other
		var next []string
		for _, line := range lines {
			r, err := profile.ParseRule(line)
			var problem *lack
			if err == nil {
				line = r.Line
				if problem = parts(r); problem == nil && r.Type != profile.RuleSubRule {
					if to, ok := policy(r.Policy); ok {
						line = replacePolicy(line, r.Policy, to)
					} else {
						problem = lacks(r.Policy, "%s is not in the configuration")
					}
				}
			}
			if problem != nil {
				delete(p.SubRules, name)
				return problem
			}
			next = append(next, line)
		}
		p.SubRules[name] = next
		return nil
	}
	// parts brings the lists and tables r names.
	parts = func(r profile.Rule) *lack {
		var problem *lack
		r.Walk(func(c profile.Rule) {
			if problem != nil {
				return
			}
			switch c.Type {
			case profile.RuleRuleSet:
				named := func(rs profile.RuleSet) bool { return rs.Name == c.Value }
				if slices.ContainsFunc(p.RuleSets, named) {
					return
				}
				i := slices.IndexFunc(cur.RuleSets, named)
				if i < 0 {
					problem = lacks(c.Value, "the rule list %s is not in the configuration")
					return
				}
				p.RuleSets = append(p.RuleSets, cur.RuleSets[i])
			case profile.RuleInboundName:
				if !slices.ContainsFunc(p.Listeners, func(l profile.Listener) bool { return l.Name == c.Value }) {
					problem = lacks(c.Value, "there is no listener %s")
				}
			}
		})
		if problem == nil && r.Type == profile.RuleSubRule {
			problem = table(r.Sub)
		}
		return problem
	}
	return func(r profile.Rule) (string, *lack) {
		to := r.Policy
		if r.Type != profile.RuleSubRule {
			var ok bool
			if to, ok = policy(r.Policy); !ok {
				return "", lacks(r.Policy, "%s is not in the configuration")
			}
		}
		if problem := parts(r); problem != nil {
			return "", problem
		}
		if to == r.Policy {
			return r.Line, nil
		}
		return replacePolicy(r.Line, r.Policy, to), nil
	}
}

// bringGroup answers the group of p that takes the place of cur's group
// name, adding it when there is none; "" when nothing can. has is what
// rules in p can name, and learns what is added; policy brings the groups
// it has as members.
func bringGroup(cur, p *profile.Profile, name string, has map[string]bool, policy func(string) (string, bool)) string {
	i := slices.IndexFunc(cur.Groups, func(g profile.Group) bool { return g.Name == name })
	if i < 0 {
		return "" // a line of the configuration that is replaced
	}
	if name == mainGroupOf(cur) {
		return mainGroupOf(p)
	}
	g := cur.Clone().Groups[i]
	if isAutoGroup(g) && len(g.Proxies) == 0 && len(g.Use) == 0 {
		to, _ := ensureAutoGroup(p, g.Country)
		has[to] = true
		return to
	}
	i = len(p.Groups)
	p.Groups = append(p.Groups, g) // before its members: they may name it
	has[name] = true
	var members []string
	for _, n := range g.Proxies {
		if to, ok := policy(n); ok && to != name && has[to] && !slices.Contains(members, to) {
			members = append(members, to)
		}
	}
	g.Proxies = members
	g.Use = slices.DeleteFunc(g.Use, func(n string) bool {
		return !slices.ContainsFunc(p.Subscriptions, func(sub profile.Subscription) bool { return sub.Name == n })
	})
	// DIRECT or REJECT alone is not the choice the group was for.
	line := slices.ContainsFunc(g.Proxies, func(n string) bool { return n != profile.PolicyDirect && n != profile.PolicyReject })
	if !line && len(g.Use) == 0 && !g.IncludeAll && g.Country == "" {
		delete(has, name)
		p.Groups = slices.Delete(p.Groups, i, i+1)
		return ""
	}
	p.Groups[i] = g
	return name
}

// follow keeps lines as they are in the profile after renameRefs(renamed).
func (o *ownRules) follow(renamed map[string]string) {
	for i, line := range o.lines {
		if r, err := profile.ParseRule(line); err == nil {
			if to, ok := renamed[r.Policy]; ok {
				o.lines[i] = replacePolicy(line, r.Policy, to)
			}
		}
	}
}

// recordImport remembers the rules of p, just imported over cur, as
// brought by an import, but for those of the person's that were kept.
// Rules listed to choose from and not kept are not theirs either. Callers
// hold s.mu.
func (s *Service) recordImport(p *profile.Profile, own ownRules) {
	next := &importedRules{Imports: 1, Rules: map[string]int{}}
	if s.imported != nil {
		next.Imports = s.imported.Imports + 1
		for h, n := range s.imported.Rules {
			if n > next.Imports-importsKept {
				next.Rules[h] = n
			}
		}
	}
	kept := map[string]bool{}
	for _, line := range own.lines {
		kept[ruleHash(line)] = true
	}
	for _, line := range p.Rules {
		h := ruleHash(line)
		if kept[h] {
			delete(next.Rules, h)
		} else {
			next.Rules[h] = next.Imports
		}
	}
	if !own.known && !own.kept {
		for _, o := range own.list {
			next.Rules[ruleHash(o.Rule)] = next.Imports
		}
	}
	s.setImportedRules(next)
}

// report puts what happened to the person's rules in an import's result.
func (o ownRules) report(res *api.ClashImportResult) {
	res.OwnRules, res.OwnRulesKnown = o.list, o.known
	res.OwnRulesKept = o.kept && len(o.lines) > 0
}
