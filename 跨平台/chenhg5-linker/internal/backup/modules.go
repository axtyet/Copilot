package backup

import (
	"bytes"
	"errors"
	"fmt"
	"net/url"
	"reflect"
	"slices"
	"strings"

	"gopkg.in/yaml.v3"

	"github.com/chenhg5/linker/internal/profile"
)

// MaxModules is how many modules a backup may hold.
const MaxModules = 100

// Module is one module in a backup (docs/modules.md), in list order: what
// it holds and how it is set. URL is a remote module's address, which may
// carry a token: a backup without secrets leaves it out and lists it in
// Omitted (kind "module").
type Module struct {
	Name     string               `json:"name"`
	URL      string               `json:"url,omitempty"`
	Interval string               `json:"interval,omitempty"`
	Enabled  bool                 `json:"enabled"`
	Via      string               `json:"via,omitempty"`
	Content  profile.Module       `json:"content"`
	Skipped  []profile.ModuleSkip `json:"skipped,omitempty"`
}

// redactModules leaves the addresses out of d.Modules, listing each.
func redactModules(d *Document) {
	for i := range d.Modules {
		m := &d.Modules[i]
		if m.URL == "" {
			continue
		}
		d.Omitted = append(d.Omitted, Omission{Kind: "module", Name: m.Name, Identity: digest(d.Salt, m.URL)})
		m.URL = ""
	}
}

// checkModules refuses modules a backup must not carry: names that are
// empty, repeated or unusable, content that is not a valid module on its
// own (every rule, host and DNS server checked again, at most 5000 rules),
// and addresses that are not https.
func checkModules(mods []Module) error {
	if len(mods) > MaxModules {
		return fmt.Errorf("a backup may hold at most %d modules", MaxModules)
	}
	seen := map[string]bool{}
	for _, m := range mods {
		if strings.TrimSpace(m.Name) == "" || len(m.Name) > 64 || strings.ContainsAny(m.Name, "\r\n\t") || seen[m.Name] {
			return errors.New("invalid module name")
		}
		seen[m.Name] = true
		if m.Content.Name != m.Name {
			return errors.New("module content does not match its name")
		}
		if m.URL != "" {
			if u, err := url.Parse(m.URL); err != nil || u.Scheme != "https" || u.Host == "" {
				return errors.New("module address is not https")
			}
		}
		b, err := yaml.Marshal(m.Content)
		if err != nil {
			return errors.New("invalid module content")
		}
		again, skips, err := profile.ParseModule(b)
		if err != nil || len(skips) > 0 || !reflect.DeepEqual(again.Rules, m.Content.Rules) {
			return errors.New("invalid module content")
		}
	}
	return nil
}

// prepareModules gives the backup's modules their addresses back from the
// current ones (same name and address) where the backup left them out.
// Modules whose address cannot be found are returned by name: they are
// restored without one, so they are no longer updated.
func prepareModules(d *Document, current []Module, omissions map[string]Omission) ([]Module, []string, error) {
	if d.Modules == nil {
		return nil, nil, nil
	}
	mods := slices.Clone(d.Modules)
	if err := checkModules(mods); err != nil {
		return nil, nil, err
	}
	if d.IncludesSecrets {
		return mods, nil, nil
	}
	var lost []string
	for i := range mods {
		m := &mods[i]
		o, ok := omissions["module:"+m.Name]
		if m.URL != "" {
			return nil, nil, errors.New("public backup contains a module address")
		}
		if !ok {
			continue
		}
		idx := slices.IndexFunc(current, func(c Module) bool { return c.Name == m.Name && c.URL != "" && digest(d.Salt, c.URL) == o.Identity })
		if idx < 0 {
			lost = append(lost, m.Name)
			continue
		}
		m.URL = current[idx].URL
	}
	for _, o := range omissions {
		if o.Kind == "module" && !slices.ContainsFunc(mods, func(m Module) bool { return m.Name == o.Name }) {
			return nil, nil, errors.New("invalid module omission metadata")
		}
	}
	return mods, lost, nil
}

// ModuleDiff says which modules a restore adds, removes, changes or puts
// in another order. Addresses never appear: a changed address shows as
// the field "url" only. With after nil (a backup from before modules were
// kept) nothing changes.
func ModuleDiff(before, after []Module) []Difference {
	if after == nil {
		return nil
	}
	public := func(m Module) Module {
		m.URL = ""
		if m.Content.Rules == nil {
			m.Content.Rules = []string{}
		}
		return m
	}
	summary := func(m Module) string {
		state := "off"
		if m.Enabled {
			state = "on"
		}
		var b bytes.Buffer
		fmt.Fprintf(&b, "%s, %d rules, %d hosts, %d DNS servers", state, len(m.Content.Rules), len(m.Content.Hosts), len(m.Content.DNSPolicy))
		if m.Via != "" {
			fmt.Fprintf(&b, ", via %s", m.Via)
		}
		if m.URL != "" {
			b.WriteString(", from an address")
		}
		return b.String()
	}
	var out []Difference
	names := func(ms []Module) []string {
		var n []string
		for _, m := range ms {
			n = append(n, m.Name)
		}
		return n
	}
	na, nb := names(before), names(after)
	sa, sb := slices.Sorted(slices.Values(na)), slices.Sorted(slices.Values(nb))
	if !slices.Equal(na, nb) && slices.Equal(sa, sb) {
		out = append(out, Difference{Section: "modules", Kind: "reordered", Name: "Order", Before: text(na), After: text(nb)})
	}
	find := func(ms []Module, name string) (Module, bool) {
		i := slices.IndexFunc(ms, func(m Module) bool { return m.Name == name })
		if i < 0 {
			return Module{}, false
		}
		return ms[i], true
	}
	all := slices.Compact(slices.Sorted(slices.Values(append(slices.Clone(na), nb...))))
	for _, name := range all {
		a, aok := find(before, name)
		b, bok := find(after, name)
		switch {
		case !aok:
			out = append(out, Difference{Section: "modules", Kind: "added", Name: name, After: summary(b)})
		case !bok:
			out = append(out, Difference{Section: "modules", Kind: "removed", Name: name, Before: summary(a)})
		case !reflect.DeepEqual(public(a), public(b)) || a.URL != b.URL:
			fields := changedFields(public(a), public(b))
			if a.URL != b.URL {
				fields = append(fields, "url")
			}
			out = append(out, Difference{Section: "modules", Kind: "modified", Name: name, Before: summary(a), After: summary(b), Fields: fields})
		}
	}
	return out
}
