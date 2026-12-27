package main

import (
	"errors"
	"fmt"
	"net"
	"os"
	"slices"
	"strings"
	"time"
)

// procInfo is one process at one moment.
type procInfo struct {
	pid, ppid int
	owner     int // macOS: the process the system holds responsible for this one; 0: not known
	name      string
	start     int64   // tells a reused pid from the same process
	cpu       float64 // seconds, user + system
	rss       float64 // MB
	mem       float64 // MB: what the system counts as this process's own (docs/benchmark.md)
}

// errNoClose: this system has no way to close another app's window without
// a permission prompt.
var errNoClose = errors.New("cannot close the window here")

// meter finds the app's processes and adds them up.
type meter struct {
	root   int
	before map[int]bool // processes that ran before the app started
	known  map[int]int64
}

func newMeter() *meter {
	m := &meter{before: map[int]bool{}, known: map[int]int64{}}
	if ps, err := listProcs(); err == nil {
		for _, p := range ps {
			m.before[p.pid] = true
		}
	}
	return m
}

// isWeb: the process belongs to the web view, not to the app itself.
func isWeb(name string) bool {
	n := strings.ToLower(name)
	return strings.Contains(n, "webkit") || strings.Contains(n, "msedgewebview2")
}

// mine picks the app's processes: the one started, everything it started,
// what was counted before and still runs, and on macOS the WebKit
// processes that came up since and have the app's owner (launchd starts
// those, so they are not its children; other programs' have another owner).
func (m *meter) mine(ps []procInfo) []procInfo {
	in := map[int]bool{m.root: true}
	owner := 0
	for _, p := range ps {
		if p.pid == m.root {
			owner = p.owner
		}
	}
	for _, p := range ps {
		if start, ok := m.known[p.pid]; ok && start == p.start {
			in[p.pid] = true
		}
		if detachedWeb && isWeb(p.name) && !m.before[p.pid] && (owner == 0 || p.owner == 0 || p.owner == owner) {
			in[p.pid] = true
		}
	}
	for more := true; more; {
		more = false
		for _, p := range ps {
			// A process older than the app is not its child: Windows
			// keeps the pid of a parent that is gone, which may be reused.
			if !in[p.pid] && in[p.ppid] && !m.before[p.pid] {
				in[p.pid], more = true, true
			}
		}
	}
	var out []procInfo
	for _, p := range ps {
		if in[p.pid] {
			m.known[p.pid] = p.start
			out = append(out, p)
		}
	}
	return out
}

func (m *meter) procs() ([]procInfo, error) {
	ps, err := listProcs()
	if err != nil {
		return nil, err
	}
	return m.mine(ps), nil
}

// stateSample is the app in one state: the median of the memory samples
// and the CPU over the whole time.
type stateSample struct {
	Mem, WebMem, RSS float64 // MB
	CPU              float64 // 100 = one CPU
	Procs, WebProcs  int
	Web              []string // the web view's processes, for an error
}

func (m *meter) measure(d, every time.Duration, alive func() error) (stateSample, error) {
	var s stateSample
	var mem, web, rss []float64
	var cpu float64
	last := map[int]procInfo{}
	t0 := time.Now()
	at := t0
	for i := 0; ; i++ {
		if err := alive(); err != nil {
			return s, err
		}
		ps, err := m.procs()
		if err != nil {
			return s, err
		}
		if len(ps) == 0 {
			return s, fmt.Errorf("no process of the app found")
		}
		at = time.Now()
		if err := fillMemory(ps); err != nil {
			return s, err
		}
		var tm, tw, tr float64
		s.Procs, s.WebProcs, s.Web = len(ps), 0, nil
		for _, p := range ps {
			tm, tr = tm+p.mem, tr+p.rss
			if isWeb(p.name) {
				tw += p.mem
				s.WebProcs++
				s.Web = append(s.Web, fmt.Sprintf("%s pid %d ppid %d owner %d", p.name, p.pid, p.ppid, p.owner))
			}
			if i > 0 { // one that started since counts from zero
				old := last[p.pid]
				if old.start != p.start {
					old.cpu = 0
				}
				cpu += p.cpu - old.cpu
			}
			last[p.pid] = p
		}
		mem, web, rss = append(mem, tm), append(web, tw), append(rss, tr)
		left := d - time.Since(t0)
		if left <= every/2 {
			break
		}
		time.Sleep(min(every, left))
	}
	s.Mem, s.WebMem, s.RSS = median(mem), median(web), median(rss)
	s.CPU = cpu / at.Sub(t0).Seconds() * 100
	return s, nil
}

func (s stateSample) record(c *clientResult, key string) {
	c.add(key+"_mem_mb", s.Mem)
	c.add(key+"_web_mem_mb", s.WebMem)
	c.add(key+"_rss_mb", s.RSS)
	c.add(key+"_cpu_pct", s.CPU)
}

// endAll asks the app to quit. An AppImage's runtime process does not pass
// the signal on, so the app inside gets it too.
func (m *meter) endAll(root *os.Process) {
	ps, _ := m.procs()
	for _, p := range ps {
		if p.pid != root.Pid && !isWeb(p.name) {
			if q, err := os.FindProcess(p.pid); err == nil {
				interrupt(q)
			}
		}
	}
	interrupt(root)
}

// waitGone waits until the app's own processes ended, and kills what is
// left after d. The system ends the web view's.
func (m *meter) waitGone(d time.Duration) {
	for end := time.Now().Add(d); ; time.Sleep(50 * time.Millisecond) {
		ps, err := m.procs()
		if err != nil || !slices.ContainsFunc(ps, func(p procInfo) bool { return !isWeb(p.name) }) {
			return
		}
		if time.Now().After(end) {
			m.killAll()
			return
		}
	}
}

// waitFree waits until nothing listens on these addresses, at most d. A
// process can be off the list, or a zombie, while its last threads still
// end and hold its ports.
func waitFree(d time.Duration, addrs ...string) {
	for end := time.Now().Add(d); len(addrs) > 0 && time.Now().Before(end); {
		l, err := net.Listen("tcp", addrs[0])
		if err != nil {
			time.Sleep(20 * time.Millisecond)
			continue
		}
		_ = l.Close()
		addrs = addrs[1:]
	}
}

func (m *meter) killAll() {
	ps, _ := m.procs()
	for _, p := range ps {
		if q, err := os.FindProcess(p.pid); err == nil {
			_ = q.Kill()
		}
	}
}
