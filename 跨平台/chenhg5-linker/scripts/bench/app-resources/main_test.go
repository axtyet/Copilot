package main

import (
	"math"
	"strings"
	"testing"
	"time"
)

func TestParsePS(t *testing.T) {
	ps := parsePS(`  501     1  10240   0:01.23 Sat Dec 26 09:00:00 2026     /System/Library/com.apple.WebKit.WebContent
  502   501   2048 1-02:03:04.50 Sat Dec  6 09:00:00 2026     /Applications/Linker Preview.app/Contents/MacOS/linker-app
garbage`)
	if len(ps) != 2 {
		t.Fatalf("%d processes: %+v", len(ps), ps)
	}
	if p := ps[0]; p.pid != 501 || p.ppid != 1 || p.rss != 10 || p.cpu != 1.23 || p.name != "com.apple.WebKit.WebContent" || p.start == 0 {
		t.Errorf("first: %+v", p)
	}
	if p := ps[1]; p.name != "linker-app" || p.cpu != 86400+2*3600+3*60+4.5 || p.start >= ps[0].start {
		t.Errorf("second: %+v", p)
	}
}

func TestParseTop(t *testing.T) {
	m := parseTop("Processes: 300 total\n5 5M in the header\n\nPID    MEM\n501    123M+\n502*   2048K-\n503    1.5G\n504    0B\n505    N/A\n")
	if len(m) != 4 || m[501] != 123 || m[502] != 2 || m[503] != 1536 || m[504] != 0 {
		t.Errorf("%v", m)
	}
}

func TestMine(t *testing.T) {
	m := &meter{root: 10, before: map[int]bool{1: true, 5: true, 30: true}, known: map[int]int64{}}
	ids := func(ps []procInfo) (out []int) {
		for _, p := range m.mine(ps) {
			out = append(out, p.pid)
		}
		return
	}
	// 12 is a grandchild listed before its parent; 30 ran before and only
	// looks like a child, its parent's pid having been reused.
	got := ids([]procInfo{{pid: 1}, {pid: 5, ppid: 1}, {pid: 12, ppid: 11, start: 3}, {pid: 11, ppid: 10, start: 2}, {pid: 10, ppid: 5, start: 1}, {pid: 30, ppid: 10}})
	if len(got) != 3 {
		t.Fatalf("got %v", got)
	}
	// 11 is gone: 12 has a new parent and still counts; the pid 11 taken
	// by another process does not.
	got = ids([]procInfo{{pid: 10, ppid: 5, start: 1}, {pid: 12, ppid: 1, start: 3}, {pid: 11, ppid: 1, start: 9}})
	if len(got) != 2 || got[0] != 10 || got[1] != 12 {
		t.Fatalf("got %v", got)
	}
}

func TestTrafficReachesUpstream(t *testing.T) {
	up, err := startUpstream()
	if err != nil {
		t.Fatal(err)
	}
	defer up.close()
	// Straight to the node: the app in between is what a run adds.
	l := startLoad(up.ln.Addr().String())
	t0 := time.Now()
	time.Sleep(1500 * time.Millisecond)
	l.stop()
	if l.failed.Load() > 0 || up.served.Load() < 5 || up.bytes.Load() < downloadBps/10 {
		t.Errorf("after %s: %d requests, %d failed, %d bytes", time.Since(t0), up.served.Load(), l.failed.Load(), up.bytes.Load())
	}
}

func run(os, cpu string, samples map[string][]float64) *results {
	return &results{Meta: meta{OS: os, Machine: cpu}, Clients: map[string]*clientResult{"linker": {Samples: samples}}}
}

func TestCompare(t *testing.T) {
	bf := &baselineFile{Machines: map[string]*results{}}
	for _, r := range []*results{
		run("linux/amd64", "A", map[string][]float64{"home_mem_mb": {300}, "home_cpu_pct": {4}, "open_growth_mb": {-2}}),
		run("linux/amd64", "B", map[string][]float64{"home_mem_mb": {340}, "home_cpu_pct": {8}, "open_growth_mb": {5}}),
	} {
		bf.Machines[kind(r.Meta)] = r
	}
	for _, c := range []struct {
		name, os, cpu     string
		mem, cpuP, growth float64
		bad               string
	}{
		{"same", "linux/amd64", "A", 300, 4, 0, ""},
		{"within 20%", "linux/amd64", "A", 355, 4.7, 10, ""},
		{"memory", "linux/amd64", "A", 365, 4, 0, "home_mem_mb"},
		{"CPU under the floor", "linux/amd64", "A", 300, 5.9, 0, ""},
		{"CPU", "linux/amd64", "A", 300, 6.5, 0, "home_cpu_pct"},
		{"leak", "linux/amd64", "A", 300, 4, 45, "open_growth_mb"},
		{"unknown CPU: memory only, highest baseline", "linux/amd64", "C", 400, 90, 0, ""},
		{"unknown CPU, memory", "linux/amd64", "C", 420, 4, 0, "home_mem_mb"},
		{"unknown system", "windows/amd64", "A", 9999, 99, 999, ""},
	} {
		_, err := compare(bf, run(c.os, c.cpu, map[string][]float64{"home_mem_mb": {c.mem}, "home_cpu_pct": {c.cpuP}, "open_growth_mb": {c.growth}}), 0.2)
		if c.bad == "" && err != nil {
			t.Errorf("%s: %v", c.name, err)
		}
		if c.bad != "" && (err == nil || !strings.Contains(err.Error(), c.bad)) {
			t.Errorf("%s: want %s, got %v", c.name, c.bad, err)
		}
	}
	// One busy round is the machine's; all of them are the app's.
	for bad, cpu := range map[string][]float64{"": {4.5, 30, 25}, "home_cpu_pct": {8, 30, 25}} {
		_, err := compare(bf, run("linux/amd64", "A", map[string][]float64{"home_mem_mb": {300}, "home_cpu_pct": cpu, "open_growth_mb": {0}}), 0.2)
		if (err != nil) != (bad != "") {
			t.Errorf("rounds %v: %v", cpu, err)
		}
	}
	if _, err := compare(bf, run("linux/amd64", "A", map[string][]float64{}), 0.2); err == nil {
		t.Error("nothing measured passed")
	}
}

func TestMedianAndTable(t *testing.T) {
	if median([]float64{3, 1, 2}) != 2 || median([]float64{4, 1, 2, 3}) != 2.5 || !math.IsNaN(median(nil)) {
		t.Error("median")
	}
	r := run("linux/amd64", "A", map[string][]float64{"home_mem_mb": {300, 310, 305}, "home_web_mem_mb": {100}, "home_rss_mb": {400}, "home_cpu_pct": {4}})
	if md := r.markdown(); !strings.Contains(md, "| Window open on Home, idle | 305 (300–310) | 100 | 400 | 4.0 |") {
		t.Error(md)
	}
}
