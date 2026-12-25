package daemon

import (
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core"
)

func usageOf(t *testing.T, s *Service, q string) api.Usage {
	t.Helper()
	v, _ := url.ParseQuery(q)
	u, err := s.Usage(v)
	if err != nil {
		t.Fatal(err)
	}
	return u
}

func item(list []api.UsageItem, name string) api.UsageItem {
	for _, it := range list {
		if it.Name == name {
			return it
		}
	}
	return api.UsageItem{}
}

func TestUsageCounting(t *testing.T) {
	s, h := newHistService(t)
	now := time.Now()
	chrome := "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

	// An open connection is counted by what it moved between samples.
	h.open = []core.Connection{{ID: "a", Process: chrome, Chain: []string{"Proxy", "jp-1"}, Upload: 100, Download: 1000}}
	s.sampleUsage(now)
	h.open[0].Upload, h.open[0].Download = 150, 4000
	s.sampleUsage(now)
	// It closes with a little more; a short one opens and closes between samples.
	h.open = nil
	h.closed = []core.Connection{
		{ID: "a", Process: chrome, Chain: []string{"Proxy", "jp-1"}, Upload: 160, Download: 5000},
		{ID: "b", Chain: []string{"DIRECT"}, Upload: 10, Download: 20},
	}
	s.sampleUsage(now)
	// The core restarts and reports the same closed connections again:
	// they must not count twice.
	h.epoch = 2
	s.sampleUsage(now)

	u := usageOf(t, s, "")
	if len(u.Days) != 1 || len(u.Months) != 1 {
		t.Fatalf("usage = %+v", u)
	}
	d := u.Days[0]
	if d.Date != now.Format(time.DateOnly) || d.Up != 170 || d.Down != 5020 {
		t.Fatalf("day = %+v", d)
	}
	if c := item(d.Apps, "Google Chrome"); c.Up != 160 || c.Down != 5000 {
		t.Fatalf("chrome = %+v", c)
	}
	if o := item(d.Apps, usageOther); o.Down != 20 {
		t.Fatalf("other = %+v", o)
	}
	if j := item(d.Vias, "jp-1"); j.Down != 5000 || d.Vias[0].Name != "jp-1" {
		t.Fatalf("vias = %+v", d.Vias)
	}
	if u.Months[0].Date != now.Format("2006-01") || u.Months[0].Down != 5020 {
		t.Fatalf("month = %+v", u.Months[0])
	}
	if len(s.usage.last) != 0 {
		t.Fatalf("still tracking %v", s.usage.last)
	}
	if _, err := s.Usage(url.Values{"days": {"0"}}); err == nil {
		t.Fatal("days=0 accepted")
	}
}

func TestUsageKeepsNinetyDays(t *testing.T) {
	path := filepath.Join(t.TempDir(), "stats.json")
	var u usageLog
	u.load(path)
	now := time.Now()
	old := now.AddDate(0, 0, -usageDays).Format(time.DateOnly)
	recent := now.AddDate(0, 0, -usageDays+1).Format(time.DateOnly)
	u.count(old, "A", "DIRECT", 1, 1)
	u.count(recent, "A", "DIRECT", 2, 3)
	u.save()
	if fi, err := os.Stat(path); err != nil || (runtime.GOOS != "windows" && fi.Mode().Perm()&0o077 != 0) {
		t.Fatalf("stats.json: %v %v", fi, err)
	}
	var again usageLog
	again.load(path)
	if again.days[old] != nil || again.days[recent] == nil || again.days[recent].Apps["A"][1] != 3 {
		t.Fatalf("loaded = %+v", again.days)
	}
}
