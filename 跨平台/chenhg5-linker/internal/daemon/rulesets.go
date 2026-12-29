package daemon

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/compile"
	"github.com/chenhg5/linker/internal/profile"
	"github.com/chenhg5/linker/internal/ruleset"
)

// Rule sets fetched from the internet: the profile's rule lists, the
// IP-ASN data its rules use, and the GeoIP / GeoSite data (geoip-cn,
// geosite-apple) the compiler adds. Linker downloads all of them to
// <home>/rulesets and the core loads its copies from there, reloading a
// file in place when it changes: an update cuts no connection. A core in
// the Linker Helper (enhanced mode) does not see such a change: the Helper
// gives it private copies made when it starts (helper.prepareConfig), so
// there a rule list with new contents reloads the core (#361). A set
// Linker has no copy of yet is an empty stand-in, so the core starts at
// once whatever the network; Linker fetches it in the background (directly,
// then through its own proxy) and its first copy reloads the core one time.
// A copy is used for as long as it exists (a failed update keeps it).

// GeoRuleSetEvery is how often the geo data updates.
var GeoRuleSetEvery = 72 * time.Hour

// maxRuleSetBytes is the largest rule set Linker downloads.
const maxRuleSetBytes = 32 << 20

// ruleSetTarget is one rule set Linker keeps a copy of.
type ruleSetTarget struct {
	key      string // cache key: the rule list's name, or the ASN / geo key
	name     string // the name shown and taken: list name, AS<n>, geoip-cn
	kind     string // list, asn, geoip, geosite
	url      string
	format   string // the profile's format, for lists
	interval string
	provider bool // a subscription's list only (downloadList)
}

func (t ruleSetTarget) every() time.Duration {
	if d, err := time.ParseDuration(t.interval); err == nil && d > 0 {
		return d
	}
	if t.kind == "geoip" || t.kind == "geosite" {
		return GeoRuleSetEvery
	}
	return RuleListEvery
}

func (s *Service) geoIndexPath() string { return filepath.Join(s.home, "rulesets", "geo.json") }

// geoIndex is every geo set the config has used (tag -> URL): their copies
// are offered to the compiler.
func (s *Service) geoIndex() map[string]string {
	s.geoMu.Lock()
	defer s.geoMu.Unlock()
	m := map[string]string{}
	if b, err := os.ReadFile(s.geoIndexPath()); err == nil {
		_ = json.Unmarshal(b, &m)
	}
	return m
}

// noteGeoSets records the geo sets a build used.
func (s *Service) noteGeoSets(sets []compile.GeoSet) {
	s.geoMu.Lock()
	s.geoUsed = slices.Clone(sets)
	s.geoMu.Unlock()
	idx := s.geoIndex()
	added := false
	for _, g := range sets {
		if idx[g.Tag] != g.URL {
			idx[g.Tag], added = g.URL, true
		}
	}
	if !added {
		return
	}
	s.geoMu.Lock()
	defer s.geoMu.Unlock()
	b, _ := json.MarshalIndent(idx, "", "  ")
	_ = os.MkdirAll(filepath.Dir(s.geoIndexPath()), 0o700)
	_ = os.WriteFile(s.geoIndexPath(), b, 0o600)
}

// geoTargets are the geo sets the config uses (the last build's), else
// every one recorded.
func (s *Service) geoTargets() []ruleSetTarget {
	s.geoMu.Lock()
	used := slices.Clone(s.geoUsed)
	s.geoMu.Unlock()
	if used == nil {
		for tag, u := range s.geoIndex() {
			used = append(used, compile.GeoSet{Tag: tag, URL: u})
		}
	}
	sort.Slice(used, func(i, j int) bool { return used[i].Tag < used[j].Tag })
	out := make([]ruleSetTarget, 0, len(used))
	for _, g := range used {
		kind := "geosite"
		if strings.HasPrefix(g.Tag, "geoip-") {
			kind = "geoip"
		}
		out = append(out, ruleSetTarget{key: profile.GeoRuleSetName(g.Tag), name: g.Tag, kind: kind, url: g.URL, format: ruleset.FormatBinary})
	}
	return out
}

// ruleSetTargets are all of them: rule lists and ASN data from p, then the
// geo sets. Callers hold s.mu.
func (s *Service) ruleSetTargets(p *profile.Profile) []ruleSetTarget {
	var out []ruleSetTarget
	provider := s.providerSets(p)
	for _, rs := range s.downloadSets(p) {
		t := ruleSetTarget{key: rs.Name, name: rs.Name, kind: "list", url: rs.URL, format: rs.Format, interval: rs.Interval, provider: provider[rs.Name]}
		if profile.IsASNRuleSet(rs.Name) {
			t.name, t.kind = "AS"+strings.TrimPrefix(rs.Name, profile.ASNRuleSetPrefix), "asn"
		}
		out = append(out, t)
	}
	return append(out, s.geoTargets()...)
}

// loaded is what the core uses for t now (api.RuleSetInfo.Loaded).
func (s *Service) loaded(t ruleSetTarget) string {
	if _, ok := s.compiledFiles[t.key]; ok {
		return "local"
	}
	if s.compiledFiles == nil { // not built yet: a copy is used once it is
		if _, ok := s.ruleSetFiles(s.prof)[t.key]; ok {
			return "local"
		}
	}
	return "waiting"
}

// RuleSets lists the downloaded rule sets (GET /v1/rulesets).
func (s *Service) RuleSets() api.RuleSetList {
	s.mu.Lock()
	targets := s.ruleSetTargets(s.prof)
	loaded := make([]string, len(targets))
	for i, t := range targets {
		loaded[i] = s.loaded(t)
	}
	s.mu.Unlock()
	out := api.RuleSetList{RuleSets: make([]api.RuleSetInfo, 0, len(targets))}
	for i, t := range targets {
		m := s.ruleListMeta(t.key)
		info := api.RuleSetInfo{Name: t.name, Kind: t.kind, Source: sourceURL(t.url), Loaded: loaded[i], Format: m.Format,
			UpdatedAt: m.UpdatedAt, TriedAt: m.TriedAt, Error: scrubURLs(m.Error, t.url), Interval: shortDuration(t.every())}
		if m.Rules > 0 {
			info.Rules = m.Rules
		}
		if m.Format != "" {
			if fi, err := os.Stat(ruleListFile(s.ruleListBase(t.key), m.Format)); err == nil {
				info.Bytes = fi.Size()
			}
		}
		out.RuleSets = append(out.RuleSets, info)
	}
	return out
}

// UpdateRuleSets downloads the named rule sets now (all when none), POST
// /v1/rulesets/update. A copy is replaced only by a download that checks
// out; a failure keeps the copy and records the error. The core is
// reloaded only for a first copy (or a changed format) of a set the
// config uses: changed contents reload in place, except in the Linker
// Helper, whose core starts over for them too (staleSets).
func (s *Service) UpdateRuleSets(ctx context.Context, req api.RuleSetUpdate) (api.RuleSetUpdateResult, error) {
	return s.updateRuleSets(ctx, req.Names, req.DryRun, true)
}

// updateRuleSets is UpdateRuleSets; explicit is false for the background
// updates, which reload the core for a set's first copy (replacing its
// empty stand-in) and, in the Linker Helper, for a rule list's new
// contents, but not for a geo copy with a new format or, in the Helper,
// new contents (those wait for the next reload).
func (s *Service) updateRuleSets(ctx context.Context, names []string, dry, explicit bool) (api.RuleSetUpdateResult, error) {
	s.mu.Lock()
	all := s.ruleSetTargets(s.prof)
	s.mu.Unlock()
	var todo []ruleSetTarget
	if len(names) == 0 {
		todo = all
	} else {
		for _, n := range names {
			i := slices.IndexFunc(all, func(t ruleSetTarget) bool { return strings.EqualFold(t.name, n) || t.key == n })
			if i < 0 {
				return api.RuleSetUpdateResult{}, errorf(api.CodeNotFound, "`linker ruleset list` shows the rule sets", "no rule set %q", n)
			}
			if !slices.ContainsFunc(todo, func(t ruleSetTarget) bool { return t.key == all[i].key }) {
				todo = append(todo, all[i])
			}
		}
	}
	out := api.RuleSetUpdateResult{Results: make([]api.RuleSetUpdateItem, 0, len(todo)), Reload: "none", DryRun: dry}
	if dry {
		s.mu.Lock()
		var first []string
		for _, t := range todo {
			out.Results = append(out.Results, api.RuleSetUpdateItem{Name: t.name})
			if s.compiledFiles != nil && s.core.Running() && s.loaded(t) != "local" {
				first = append(first, t.name)
			}
		}
		s.mu.Unlock()
		if len(first) > 0 && explicit {
			out.Reload = "would_reload"
			out.ReloadReason, out.ReloadFor = reloadReason(first, nil), first
		}
		return out, nil
	}
	s.updMu.Lock()
	defer s.updMu.Unlock()
	s.ruleBusy.Store(true)
	defer s.ruleBusy.Store(false)
	for _, t := range todo {
		item := api.RuleSetUpdateItem{Name: t.name}
		l, err := s.fetchRuleSet(ctx, t)
		if err == nil {
			item.Changed, err = s.storeRuleList(t.key, l)
		}
		if err == nil {
			if l.Rules > 0 {
				item.Rules = l.Rules
			}
			if fi, serr := os.Stat(ruleListFile(s.ruleListBase(t.key), l.Format)); serr == nil {
				item.Bytes = fi.Size()
			}
			s.event("rules", "rule set %s updated (%s)", t.name, l.Kind)
		} else {
			item.Error = scrubURLs(shortError(err), t.url)
			m := s.ruleListMeta(t.key)
			m.Error, m.TriedAt = item.Error, time.Now().UTC()
			s.saveRuleListMeta(t.key, m)
			s.event("rules", "rule set %s: update failed, the copy from before is kept: %s", t.name, item.Error)
		}
		out.Results = append(out.Results, item)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	// A core that is not running loads the copies when it starts.
	if s.compiledFiles == nil || !s.core.Running() {
		return out, nil
	}
	cur := s.ruleSetFiles(s.prof)
	stale := s.staleSets(cur)
	var first, changed []string
	for _, t := range all {
		geo := t.kind == "geoip" || t.kind == "geosite"
		if a, b := s.compiledFiles[t.key], cur[t.key]; a != b && b.Path != "" {
			// A first copy replaces an empty stand-in: load it now. A geo
			// copy in a new format waits for the next reload unless asked.
			if explicit || !geo || a.Path == "" {
				first = append(first, t.name)
			}
		} else if stale[t.key] && (explicit || !geo) {
			changed = append(changed, t.name)
		}
	}
	if len(first)+len(changed) == 0 {
		return out, nil // nothing new, or geo copies that wait for the next reload
	}
	if _, err := s.apply(s.prof, false, sum(api.SumRuleListsUpdated, "rule lists downloaded")); err != nil {
		return out, err
	}
	out.Reload, out.ReloadReason, out.ReloadFor = "reloaded", reloadReason(first, changed), append(first, changed...)
	return out, nil
}

// reloadReason says why the core starts over: sets that got their first
// copy, and sets whose new contents the Helper's core cannot load in place.
func reloadReason(first, changed []string) string {
	var why []string
	if len(first) > 0 {
		why = append(why, fmt.Sprintf("first copy of %s: the core starts over to load it, which ends open connections; later updates reload in place", strings.Join(first, ", ")))
	}
	if len(changed) > 0 {
		why = append(why, fmt.Sprintf("new contents of %s: the core runs in the Linker Helper (enhanced mode) with its own copies, so it starts over to load them, which ends open connections", strings.Join(changed, ", ")))
	}
	return strings.Join(why, "; ")
}

// configSetFiles stats the rule set files cfg loads, by path.
func configSetFiles(cfg []byte) map[string]os.FileInfo {
	var c struct {
		Route struct {
			RuleSet []struct{ Type, Path string } `json:"rule_set"`
		} `json:"route"`
	}
	_ = json.Unmarshal(cfg, &c)
	out := map[string]os.FileInfo{}
	for _, rs := range c.Route.RuleSet {
		if rs.Type != "local" || rs.Path == "" {
			continue
		}
		if fi, err := os.Stat(rs.Path); err == nil {
			out[rs.Path] = fi
		}
	}
	return out
}

// staleSets are the sets in files (cache keys) that the running core loaded
// and whose file was replaced since. Only a core in the Linker Helper has
// any: it runs on private copies the Helper made when it started, while a
// core in this process watches the files and reloads them by itself.
// Callers hold s.mu.
func (s *Service) staleSets(files map[string]compile.LocalRuleSet) map[string]bool {
	sw, ok := s.core.(switcher)
	if !ok || !sw.Remoted() {
		return nil
	}
	stale := map[string]bool{}
	for key, f := range files {
		was, loaded := s.runSetFiles[f.Path]
		if !loaded {
			continue
		}
		// storeRuleList replaces a file only when its contents change, with
		// a new file: comparing identity and time needs no reading.
		now, err := os.Stat(f.Path)
		if err == nil && !(os.SameFile(was, now) && was.Size() == now.Size() && was.ModTime().Equal(now.ModTime())) {
			stale[key] = true
		}
	}
	return stale
}

// fetchRuleSet downloads t and checks it before anything is replaced: not
// larger than maxRuleSetBytes, a list Linker can read, and for the geo
// data a whole sing-box binary rule set.
func (s *Service) fetchRuleSet(ctx context.Context, t ruleSetTarget) (*ruleset.List, error) {
	body, err := s.downloadList(ctx, t.url, t.provider)
	if err != nil {
		return nil, err
	}
	if len(body) >= maxRuleSetBytes {
		return nil, fmt.Errorf("larger than %d MB", maxRuleSetBytes>>20)
	}
	if t.kind == "asn" {
		if _, err := ruleset.ASNPrefixes(body); err != nil {
			return nil, err
		}
	}
	l, err := ruleset.Convert(body)
	if err != nil {
		return nil, err
	}
	if (t.kind == "geoip" || t.kind == "geosite") && l.Kind != "sing-box binary" {
		return nil, fmt.Errorf("not a sing-box binary rule set (%s)", l.Kind)
	}
	return l, nil
}

// ruleDataState is Status.RuleData: the sets the running config stands in
// for that still have no copy. Callers hold s.mu.
func (s *Service) ruleDataState(running bool) *api.RuleDataState {
	if !running || len(s.runPending) == 0 {
		return nil
	}
	var st api.RuleDataState
	for _, key := range s.runPending {
		m := s.ruleListMeta(key)
		if m.Format != "" {
			continue
		}
		st.Pending = append(st.Pending, ruleSetDisplayName(key))
		if st.Error == "" {
			st.Error = m.Error
		}
	}
	if len(st.Pending) == 0 {
		return nil
	}
	st.Downloading = s.ruleBusy.Load()
	return &st
}

// ruleSetDisplayName is the name GET /v1/rulesets shows for a cache key.
func ruleSetDisplayName(key string) string {
	switch {
	case profile.IsGeoRuleSet(key):
		return strings.TrimPrefix(key, profile.GeoRuleSetPrefix)
	case profile.IsASNRuleSet(key):
		return "AS" + strings.TrimPrefix(key, profile.ASNRuleSetPrefix)
	}
	return key
}

// dueRuleSets are the rule sets to download now: never downloaded, or
// older than their interval. A failed try waits ten minutes, or one
// minute for a set Linker has no copy of yet (its rules match nothing
// meanwhile; once a line works the next try goes through it).
func (s *Service) dueRuleSets() []string {
	s.mu.Lock()
	all := s.ruleSetTargets(s.prof)
	s.mu.Unlock()
	var due []string
	now := time.Now()
	for _, t := range all {
		m := s.ruleListMeta(t.key)
		wait := 10 * time.Minute
		if m.Format == "" {
			wait = time.Minute
		}
		if m.Error != "" && now.Sub(m.TriedAt) < wait {
			continue
		}
		if m.Format == "" || now.Sub(m.UpdatedAt) >= t.every() {
			due = append(due, t.key)
		}
	}
	return due
}

// shortDuration is d without empty units: 72h, 1h30m, 90s.
func shortDuration(d time.Duration) string {
	out := d.String()
	if strings.HasSuffix(out, "m0s") {
		out = strings.TrimSuffix(out, "0s")
	}
	if strings.HasSuffix(out, "h0m") {
		out = strings.TrimSuffix(out, "0m")
	}
	return out
}

// sourceURL is where a rule set comes from, without anything that may be
// a token: scheme://host/… (a path, even a file name, can be one).
func sourceURL(raw string) string { return MaskURL(raw) }
