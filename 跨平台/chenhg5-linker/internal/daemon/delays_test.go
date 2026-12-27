package daemon

import (
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"sync"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core"
)

func TestDelayCache(t *testing.T) {
	var c delayCache
	t0 := time.Now()
	c.record([]core.Delay{{Name: "hk", MS: 120}, {Name: "jp", Error: "timeout"}}, t0, nil)
	c.record([]core.Delay{{Name: "hk", MS: 90}}, t0.Add(time.Minute), nil)
	got := c.fresh(t0.Add(2 * time.Minute))
	if got["hk"].MS != 90 || got["jp"].Error != "timeout" || len(got) != 2 {
		t.Fatalf("fresh = %+v", got)
	}
	// jp was measured 11 minutes ago: not current; hk (10 min) is.
	got = c.fresh(t0.Add(11 * time.Minute))
	if _, ok := got["jp"]; ok || got["hk"].MS != 90 {
		t.Fatalf("after ttl = %+v", got)
	}
	// Older measurements are kept, for pages that show their age.
	if all := c.within(t0.Add(48*time.Hour), 0); len(all) != 2 || all["jp"].Error != "timeout" {
		t.Fatalf("all = %+v", all)
	}
}

// Measurements survive a restart (delays.json, 0600).
func TestDelaysPersist(t *testing.T) {
	path := filepath.Join(t.TempDir(), "delays.json")
	var c delayCache
	c.load(path)
	at := time.Now().Add(-30 * time.Hour).Round(time.Second)
	c.record([]core.Delay{{Name: "hk", MS: 120}, {Name: "jp", Error: "i/o timeout", ErrorCode: api.ReasonDelayTimeout}}, at, nil)
	var again delayCache
	again.load(path)
	got := again.within(time.Now(), 0)
	if got["hk"].MS != 120 || got["jp"].ErrorCode != api.ReasonDelayTimeout || !got["hk"].At.Equal(at) {
		t.Fatalf("after reload: %+v", got)
	}
	if st, err := os.Stat(path); err != nil || (runtime.GOOS != "windows" && st.Mode().Perm() != 0o600) {
		t.Fatalf("delays.json: %v %v", st, err)
	}
	// A broken file starts empty instead of failing.
	if err := os.WriteFile(path, []byte("{"), 0o600); err != nil {
		t.Fatal(err)
	}
	var broken delayCache
	broken.load(path)
	if len(broken.within(time.Now(), 0)) != 0 {
		t.Fatal("broken file read")
	}
}

// Lines removed from the profile or a subscription lose their results, and
// at most delayMax are kept: the newest.
func TestDelaysPrunedAndCapped(t *testing.T) {
	var c delayCache
	t0 := time.Now()
	c.record([]core.Delay{{Name: "old", MS: 1}, {Name: "hk", MS: 2}}, t0, nil)
	c.record([]core.Delay{{Name: "jp", MS: 3}, {Name: "DIRECT", MS: 4}}, t0, map[string]bool{"hk": true, "jp": true})
	if got := c.within(t0, 0); len(got) != 3 || got["old"].MS != 0 || got["DIRECT"].MS != 4 {
		t.Fatalf("after removal (what was just measured stays): %+v", got)
	}
	var many []core.Delay
	for i := range delayMax + 50 {
		many = append(many, core.Delay{Name: fmt.Sprint("n", i), MS: i + 1})
	}
	c.record(many[:50], t0.Add(-time.Hour), nil) // the oldest
	c.record(many[50:], t0, nil)
	got := c.within(t0, 0)
	if len(got) != delayMax {
		t.Fatalf("%d kept, want %d", len(got), delayMax)
	}
	if _, ok := got["n0"]; ok {
		t.Fatal("an oldest measurement kept past the limit")
	}
}

func TestDelaysQuery(t *testing.T) {
	s, _ := newHistService(t)
	now := time.Now()
	s.delays.record([]core.Delay{{Name: "new", MS: 1}}, now, nil)
	s.delays.record([]core.Delay{{Name: "old", MS: 2}}, now.Add(-2*time.Hour), nil)
	for q, want := range map[string]int{"": 1, "max_age=600": 1, "max_age=0": 2, "max_age=86400": 2} {
		v, _ := url.ParseQuery(q)
		got, err := s.DelaysQuery(v)
		if err != nil || len(got.Delays) != want {
			t.Errorf("%q: %d delays, want %d (%v)", q, len(got.Delays), want, err)
		}
	}
	for _, q := range []string{"max_age=-1", "max_age=x"} {
		v, _ := url.ParseQuery(q)
		if _, err := s.DelaysQuery(v); err == nil {
			t.Errorf("%q accepted", q)
		}
	}
	// The menu bar keeps to current measurements.
	if d := s.Delays().Delays; len(d) != 1 || d["new"].MS != 1 {
		t.Fatalf("menu bar delays: %+v", d)
	}
}

// Tests run concurrently (the window, the menu bar, speed picks): -race.
func TestDelayCacheConcurrent(t *testing.T) {
	var c delayCache
	c.load(filepath.Join(t.TempDir(), "delays.json"))
	var wg sync.WaitGroup
	for i := range 20 {
		wg.Add(2)
		go func() {
			defer wg.Done()
			c.record([]core.Delay{{Name: fmt.Sprint("n", i%5), MS: i}}, time.Now(), nil)
		}()
		go func() {
			defer wg.Done()
			_ = c.fresh(time.Now())
		}()
	}
	wg.Wait()
	if n := len(c.fresh(time.Now())); n != 5 {
		t.Fatalf("entries = %d", n)
	}
}

// hasSpeed: the menu bar shows the speed.
func hasSpeed(s *Service) bool {
	style, _ := s.MenuBar()
	return style != api.MenuBarIcon
}

func TestMenuBarSpeedSetting(t *testing.T) {
	home := t.TempDir()
	open := func(app string) *Service {
		s, err := New(Config{Home: home, Core: nopCore{}, SystemProxy: nopProxy{}, AppExe: app})
		if err != nil {
			t.Fatal(err)
		}
		return s
	}
	s := open("/Applications/Linker.app/Contents/MacOS/linker-app")
	set := s.Settings()
	if set.MenuBarSpeed == nil || !*set.MenuBarSpeed || !hasSpeed(s) {
		t.Fatalf("default = %v", set.MenuBarSpeed)
	}
	off := false
	set.MenuBarSpeed, set.LaunchAtLogin = &off, nil
	if _, err := s.SetSettings(set); err != nil {
		t.Fatal(err)
	}
	if hasSpeed(s) || hasSpeed(open("/Applications/Linker.app/Contents/MacOS/linker-app")) {
		t.Fatal("the choice did not stick")
	}
	// Outside the app there is no menu bar.
	cli := open("")
	if cli.Settings().MenuBarSpeed != nil {
		t.Fatal("menu_bar_speed outside the app")
	}
	on := true
	if _, err := cli.SetSettings(api.Settings{Listen: cli.Settings().Listen, MenuBarSpeed: &on}); err == nil {
		t.Fatal("set outside the app")
	}
}
