package main

import (
	"path"
	"strconv"
	"strings"
	"time"
)

// parsePS reads macOS's `ps -axo pid=,ppid=,rss=,time=,lstart=,comm=`:
//
//	501 1 123456 0:01.23 Sat Dec 26 09:00:00 2026 /System/…/com.apple.WebKit.WebContent
func parsePS(s string) []procInfo {
	var out []procInfo
	for _, l := range strings.Split(s, "\n") {
		f := strings.Fields(l)
		if len(f) < 10 {
			continue
		}
		pid, err1 := strconv.Atoi(f[0])
		ppid, err2 := strconv.Atoi(f[1])
		rss, err3 := strconv.ParseFloat(f[2], 64)
		if err1 != nil || err2 != nil || err3 != nil {
			continue
		}
		start, _ := time.Parse("Mon Jan 2 15:04:05 2006", strings.Join(f[4:9], " "))
		out = append(out, procInfo{pid: pid, ppid: ppid, rss: rss / 1024, cpu: clock(f[3]), start: start.Unix(),
			name: path.Base(strings.Join(f[9:], " "))})
	}
	return out
}

// clock reads ps's CPU time, [[dd-]hh:]mm:ss.cc, in seconds.
func clock(s string) float64 {
	var days float64
	if d, rest, ok := strings.Cut(s, "-"); ok {
		days, _ = strconv.ParseFloat(d, 64)
		s = rest
	}
	var t float64
	for _, p := range strings.Split(s, ":") {
		v, _ := strconv.ParseFloat(p, 64)
		t = t*60 + v
	}
	return days*86400 + t
}

// parseTop reads the "PID MEM" table of `top -l 1 -stats pid,mem` in MB.
func parseTop(s string) map[int]float64 {
	out := map[int]float64{}
	units := map[byte]float64{'B': 1.0 / (1 << 20), 'K': 1.0 / 1024, 'M': 1, 'G': 1024}
	table := false
	for _, l := range strings.Split(s, "\n") {
		f := strings.Fields(l)
		if len(f) < 2 {
			continue
		}
		if f[0] == "PID" {
			table = true
			continue
		}
		pid, err := strconv.Atoi(strings.TrimRight(f[0], "*"))
		if !table || err != nil {
			continue
		}
		v := strings.TrimRight(f[1], "+-")
		if v == "" {
			continue
		}
		unit, ok := units[v[len(v)-1]]
		n, err := strconv.ParseFloat(v[:len(v)-1], 64)
		if ok && err == nil {
			out[pid] = n * unit
		}
	}
	return out
}
