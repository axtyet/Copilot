package netaudit

import (
	"encoding/json"
	"fmt"
	"net/netip"
	"sort"
)

// Redact removes network addresses and local domain/service identifiers for export.
// Findings are kept, but their raw evidence is omitted. It operates on a deep copy.
func Redact(r Report) Report {
	b, _ := json.Marshal(r)
	var out Report
	_ = json.Unmarshal(b, &out)
	out.Redacted = true
	snapshot := func(s *Snapshot) {
		for i := range s.Interfaces {
			for j, a := range s.Interfaces[i].Addresses {
				s.Interfaces[i].Addresses[j] = mask(a)
			}
		}
		for i := range s.Routes {
			s.Routes[i].Destination = mask(s.Routes[i].Destination)
			s.Routes[i].Gateway = mask(s.Routes[i].Gateway)
		}
		for i := range s.Resolvers {
			d := &s.Resolvers[i]
			if d.Domain != "" {
				d.Domain = "<domain>"
			}
			for j, a := range d.Servers {
				d.Servers[j] = mask(a)
			}
		}
	}
	findings := func(xs []Finding) {
		for i := range xs {
			xs[i].Evidence = nil
		}
	}
	snapshot(&out.Snapshot)
	findings(out.Findings)
	for i := range out.Services {
		out.Services[i].Service = fmt.Sprintf("service-%d", i+1)
		for j, a := range out.Services[i].Servers {
			out.Services[i].Servers[j] = mask(a)
		}
	}
	for i := range out.Lookups {
		out.Lookups[i].Target = mask(out.Lookups[i].Target)
	}
	for i := range out.Port53 {
		out.Port53[i] = "<listener>"
	}
	if out.Changes != nil {
		if d := out.Changes.DNS; d != nil {
			keys := []string{}
			for k := range d.Services {
				keys = append(keys, k)
			}
			sort.Strings(keys)
			m := map[string]*DNSEntry{}
			for i, k := range keys {
				v := d.Services[k]
				for j, a := range v.Before {
					v.Before[j] = mask(a)
				}
				for j, a := range v.Installed {
					v.Installed[j] = mask(a)
				}
				if v.Error != "" {
					v.Error = "DNS operation detail omitted"
				}
				m[fmt.Sprintf("service-%d", i+1)] = v
			}
			d.Services = m
		}
		if s := out.Changes.Session; s != nil {
			snapshot(&s.Before)
			if s.Active != nil {
				snapshot(s.Active)
			}
			if s.After != nil {
				snapshot(s.After)
			}
			findings(s.Residuals)
		}
	}
	return out
}
func mask(s string) string {
	if s == "" || s == "default" {
		return s
	}
	if p, ok := ParsePrefix(s); ok {
		family := 4
		if p.Addr().Is6() {
			family = 6
		}
		return fmt.Sprintf("IPv%d/%d", family, p.Bits())
	}
	if a, e := netip.ParseAddr(s); e == nil {
		if a.Is4() {
			return "<IPv4>"
		}
		return "<IPv6>"
	}
	return "<address>"
}
