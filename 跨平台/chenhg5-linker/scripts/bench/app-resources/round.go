package main

import (
	"fmt"
	"os"
	"path/filepath"
	"time"
)

// runRound measures every state once: one start of the app in lightweight
// mode (no window, no web view), then one with the usual settings, silent
// as at login, whose window is then opened on Home, moved to Requests with
// traffic flowing, left there for o.open in the last round, and closed.
func runRound(o *options, a *linkerApp, up *upstream, c *clientResult, round int) {
	last := round == o.rounds-1
	name := fmt.Sprintf("r%d", round+1)
	fail := func(what string, err error) {
		logf("%s: %v", what, err)
		c.Errors = append(c.Errors, fmt.Sprintf("round %d, %s: %v", round+1, what, err))
	}
	shot := func(state string) {
		if !o.shots || round != 0 && !(last && state == "open") {
			return
		}
		if err := screenshot(filepath.Join(o.out, state+".png")); err != nil {
			logf("screenshot: %v", err) // helps to check a run; not a result
		}
	}
	// state measures the app as it is now and records it under key.
	state := func(m *meter, key string, webView bool) bool {
		time.Sleep(o.settle)
		s, err := m.measure(o.window, o.every, a.alive)
		if err != nil {
			fail(key, err)
			return false
		}
		shot(key)
		if webView != (s.WebProcs > 0) {
			fail(key, fmt.Errorf("%d web view processes, want some: %v %v", s.WebProcs, webView, s.Web))
		}
		s.record(c, key)
		logf("%-9s memory %.0f MB (web view %.0f), RSS %.0f MB, CPU %.1f%%, %d processes", key, s.Mem, s.WebMem, s.RSS, s.CPU, s.Procs)
		return true
	}

	func() {
		m := newMeter()
		defer a.stop(m)
		if err := a.start(name+"-light", true); err != nil {
			fail("lightweight start", err)
			return
		}
		m.root = a.pid()
		state(m, "light", false)
	}()

	m := newMeter()
	defer a.stop(m)
	if err := a.start(name, false); err != nil {
		fail("start", err)
		return
	}
	m.root = a.pid()
	state(m, "silent", true)
	if err := a.show("home"); err != nil {
		fail("open the window", err)
		return
	}
	state(m, "home", true)

	l := startLoad(mixedAddr)
	stopped := false
	stopLoad := func() {
		if !stopped {
			l.stop()
			stopped = true
		}
	}
	defer stopLoad()
	if err := a.show("requests"); err != nil {
		fail("open Requests", err)
		return
	}
	served, bytes, t0 := up.served.Load(), up.bytes.Load(), time.Now()
	state(m, "requests", true)
	if err := flowed(up, served, bytes, time.Since(t0)); err != nil {
		fail("traffic", err)
	}
	if last && o.open > 0 {
		openFor(o, a, m, c, fail)
		shot("open")
	}
	stopLoad()
	if f := l.failed.Load(); f*100 > l.sent.Load() {
		fail("traffic", fmt.Errorf("%d of %d requests failed", f, l.sent.Load()))
	}
	switch err := closeWindow(); err {
	case errNoClose:
	case nil:
		state(m, "closed", true)
	default:
		fail("close the window", err)
	}
}

// flowed checks that the traffic went through the app to our server.
func flowed(up *upstream, served, bytes int64, d time.Duration) error {
	n, b := up.served.Load()-served, up.bytes.Load()-bytes
	if want := int64(d.Seconds() * requestsPerSecond * 0.8); n < want {
		return fmt.Errorf("%d requests arrived, want at least %d", n, want)
	}
	if want := int64(d.Seconds() * downloadBps * 0.8); b < want {
		return fmt.Errorf("%d bytes downloaded, want at least %d", b, want)
	}
	return nil
}

// openFor leaves the window open on Requests under traffic and takes a
// sample a minute; the first and the last five minutes are compared.
func openFor(o *options, a *linkerApp, m *meter, c *clientResult, fail func(string, error)) {
	every := time.Minute
	if o.open < 20*time.Minute { // a short trial run
		every = o.open / 20
	}
	logf("window open under traffic for %s", o.open)
	end := time.Now().Add(o.open)
	for t0 := time.Now(); time.Now().Before(end); {
		s, err := m.measure(every, every/4, a.alive)
		if err != nil {
			fail("open", err)
			return
		}
		c.Series = append(c.Series, point{Minute: round3(time.Since(t0).Minutes()), Mem: round3(s.Mem), WebMem: round3(s.WebMem), RSS: round3(s.RSS), CPU: round3(s.CPU)})
		if n := len(c.Series); n%10 == 0 {
			logf("open      %.0f min: memory %.0f MB, CPU %.1f%%", c.Series[n-1].Minute, s.Mem, s.CPU)
		}
	}
	n := max(1, min(5, len(c.Series)/4))
	first, tail := c.Series[:n], c.Series[len(c.Series)-n:]
	c.add("open_mem_mb", pick(tail, func(p point) float64 { return p.Mem }))
	c.add("open_web_mem_mb", pick(tail, func(p point) float64 { return p.WebMem }))
	c.add("open_rss_mb", pick(tail, func(p point) float64 { return p.RSS }))
	c.add("open_cpu_pct", pick(tail, func(p point) float64 { return p.CPU }))
	c.add("open_growth_mb", pick(tail, func(p point) float64 { return p.Mem })-pick(first, func(p point) float64 { return p.Mem }))
}

func pick(ps []point, f func(point) float64) float64 {
	xs := make([]float64, len(ps))
	for i, p := range ps {
		xs[i] = f(p)
	}
	return median(xs)
}

func fileSaved(path string) error {
	if st, err := os.Stat(path); err != nil || st.Size() == 0 {
		return fmt.Errorf("nothing saved at %s", path)
	}
	return nil
}
