package daemon

import (
	"errors"
	"net/netip"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"golang.org/x/net/publicsuffix"

	"github.com/chenhg5/linker/internal/api"
)

// Data usage by site, on iPhone only: a Packet Tunnel is not told which
// app made a connection, so there the site stands in for it. Elsewhere no
// site is written down: the request history stays in memory.

// Limits on what is kept. A day or hour holds up to twice as many sites as
// it keeps; past that the smallest go under usageOther, so a site that
// starts late in the day is not lost to the first ones seen.
const (
	usageDaySites  = 50
	usageHourSites = 25
	usageSiteLines = 8  // lines per site; more go under usageOther
	usageSiteDays  = 31 // days that keep sites (the longest range is 30)
)

// usageSites is bytes [up, down] by site, then by line (a node, DIRECT).
// The site "" is connections to an address without a name.
type usageSites map[string]map[string]*[2]int64

// siteOf is host's site: its registrable domain by the public suffix list
// (www.example.co.uk is example.co.uk), the name itself when it has none
// (localhost), "" for an address or no host.
func siteOf(host string) string {
	name := strings.TrimSuffix(strings.ToLower(strings.TrimSpace(host)), ".")
	if _, err := netip.ParseAddr(strings.Trim(name, "[]")); err == nil {
		return ""
	}
	if d, err := publicsuffix.EffectiveTLDPlusOne(name); err == nil {
		return d
	}
	return name
}

// countSite adds bytes to the day's and hour's site, by line.
func (u *usageLog) countSite(day, hour, site, via string, up, down int64) {
	if !u.sites || up <= 0 && down <= 0 {
		return
	}
	u.mu.Lock()
	defer u.mu.Unlock()
	add := func(buckets map[string]*usageDay, key string, limit int) {
		d := buckets[key]
		if d == nil {
			return // countAt made it
		}
		if d.Sites == nil {
			d.Sites = usageSites{}
		}
		d.Sites.add(site, via, max(up, 0), max(down, 0))
		if len(d.Sites) > 2*limit {
			d.Sites.fold(limit)
		}
	}
	add(u.days, day, usageDaySites)
	add(u.hours, hour, usageHourSites)
	u.dirty = true
}

func (m usageSites) add(site, line string, up, down int64) {
	lines := m[site]
	if lines == nil {
		lines = map[string]*[2]int64{}
		m[site] = lines
	}
	if lines[line] == nil && len(lines) >= usageSiteLines {
		line = usageOther
	}
	v := lines[line]
	if v == nil {
		v = new([2]int64)
		lines[line] = v
	}
	v[0] += up
	v[1] += down
}

// total is a site's bytes over its lines.
func (m usageSites) total(site string) (n [2]int64) {
	for _, v := range m[site] {
		n[0] += v[0]
		n[1] += v[1]
	}
	return n
}

// fold keeps the keep largest sites and puts the others under usageOther.
func (m usageSites) fold(keep int) {
	size := map[string]int64{}
	var names []string
	for s := range m {
		if s != usageOther {
			n := m.total(s)
			size[s] = n[0] + n[1]
			names = append(names, s)
		}
	}
	if len(names) <= keep {
		return
	}
	sort.Slice(names, func(i, j int) bool {
		if size[names[i]] != size[names[j]] {
			return size[names[i]] > size[names[j]]
		}
		return names[i] < names[j]
	})
	for _, s := range names[keep:] {
		for line, v := range m[s] {
			m.add(usageOther, line, v[0], v[1])
		}
		delete(m, s)
	}
}

// totals is the bytes by site, as the other dimensions keep them.
func (m usageSites) totals() map[string]*[2]int64 {
	out := make(map[string]*[2]int64, len(m))
	for s := range m {
		n := m.total(s)
		out[s] = &n
	}
	return out
}

// pruneSites drops sites older than usageSiteDays and says whether there
// were any; u.mu is held.
func (u *usageLog) pruneSites(now time.Time) (pruned bool) {
	cut := now.AddDate(0, 0, -usageSiteDays+1).Format(time.DateOnly)
	for d, day := range u.days {
		if d < cut && day != nil && day.Sites != nil {
			day.Sites, pruned = nil, true
		}
	}
	return pruned
}

// clearSites forgets every site, by day and by hour, and saves at once.
// The bytes stay counted by line.
func (u *usageLog) clearSites() error {
	u.mu.Lock()
	defer u.mu.Unlock()
	for _, buckets := range []map[string]*usageDay{u.days, u.hours} {
		for _, d := range buckets {
			if d != nil && d.Sites != nil {
				d.Sites, u.dirty = nil, true
			}
		}
	}
	return u.saveLocked(time.Now())
}

// hasSites: some day or hour holds a site.
func (u *usageLog) hasSites() bool {
	u.mu.Lock()
	defer u.mu.Unlock()
	for _, buckets := range []map[string]*usageDay{u.days, u.hours} {
		for _, d := range buckets {
			if d != nil && len(d.Sites) > 0 {
				return true
			}
		}
	}
	return false
}

// ClearSites is POST /v1/stats/sites/clear: the sites in the data usage
// are removed from memory and from stats.json. Connections that are open
// count under their site again from here on.
func (s *Service) ClearSites(req api.ClearSites) (api.Change, error) {
	s.usage.sample.Lock() // not in the middle of a sample
	defer s.usage.sample.Unlock()
	ch := sum(api.SumStatsSitesCleared, "site history cleared").change(api.Change{DryRun: req.DryRun})
	ch.Changed = s.usage.hasSites()
	if req.DryRun {
		return ch, nil
	}
	if err := s.usage.clearSites(); err != nil {
		return api.Change{}, errorf(api.CodeInternal, "try again", "the site history could not be saved without its sites: %v", err)
	}
	ch.Applied = true
	return ch, nil
}

// usageFolder is where the iPhone app keeps stats.json: a folder of its
// own under the home directory, which the app leaves out of the phone's
// backups (keepUsageOutOfBackups in ios/Shared), since the file holds sites. The mark
// is on the folder because each save replaces the file.
const usageFolder = "usage"

// usagePath is where stats.json is; on iPhone it moves there from the
// home directory, where it was before it had sites.
func usagePath(home, platform string) string {
	old := filepath.Join(home, "stats.json")
	if platform != PlatformIOS {
		return old
	}
	dir := filepath.Join(home, usageFolder)
	_ = os.MkdirAll(dir, 0o700)
	path := filepath.Join(dir, "stats.json")
	if _, err := os.Stat(path); errors.Is(err, os.ErrNotExist) {
		_ = os.Rename(old, path)
	}
	return path
}

// allSites is the day's bytes by site with those that have none (counted
// before there were sites, or cleared since) under usageOther, so the
// total is the day's whichever way it is split.
func (d *usageDay) allSites() usageSites {
	out := usageSites{}
	byLine := map[string]int64{}
	var rest [2]int64
	for site, lines := range d.Sites {
		for line, n := range lines {
			out.add(site, line, n[0], n[1])
			byLine[line] += n[0] + n[1]
			rest[0] -= n[0]
			rest[1] -= n[1]
		}
	}
	var names []string
	for line, n := range d.Vias {
		names = append(names, line)
		rest[0] += n[0]
		rest[1] += n[1]
	}
	// The line is only as good as the sites' own lines (which have an Other
	// too): the largest gaps first, and never more than what is missing.
	gap := func(line string) int64 { return d.Vias[line][0] + d.Vias[line][1] - byLine[line] }
	sort.Slice(names, func(i, j int) bool {
		if a, b := gap(names[i]), gap(names[j]); a != b {
			return a > b
		}
		return names[i] < names[j]
	})
	for _, line := range names {
		if gap(line) <= 0 {
			break
		}
		up, down := min(max(rest[0], 0), d.Vias[line][0]), min(max(rest[1], 0), d.Vias[line][1])
		if up+down > 0 {
			out.add(usageOther, line, up, down)
			rest[0] -= up
			rest[1] -= down
		}
	}
	if rest[0] > 0 || rest[1] > 0 {
		out.add(usageOther, usageOther, max(rest[0], 0), max(rest[1], 0))
	}
	return out
}

// siteLines says, for each item of a series by site, which lines carried
// it in the buckets keys. Sites that are no item of their own add to other.
func siteLines(items []api.UsageSeriesItem, src map[string]*usageDay, keys []string) {
	own := map[string]int{}
	other := -1
	for i, it := range items {
		if it.Other {
			other = i
		} else {
			own[it.Name] = i
		}
	}
	sums := make([]map[string]*[2]int64, len(items))
	for _, k := range keys {
		if src[k] == nil {
			continue
		}
		for site, lines := range src[k].allSites() {
			i, ok := own[site]
			if !ok {
				if i = other; i < 0 {
					continue
				}
			}
			if sums[i] == nil {
				sums[i] = map[string]*[2]int64{}
			}
			merge(sums[i], lines)
		}
	}
	for i := range items {
		items[i].Lines = usageItems(sums[i])
	}
}
