package main

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"syscall"
)

const (
	detachedWeb = false
	memMeaning  = "PSS: resident memory, each shared page divided among the processes that share it"
)

func listProcs() ([]procInfo, error) {
	ents, err := os.ReadDir("/proc")
	if err != nil {
		return nil, err
	}
	var out []procInfo
	for _, e := range ents {
		pid, err := strconv.Atoi(e.Name())
		if err != nil {
			continue
		}
		b, err := os.ReadFile("/proc/" + e.Name() + "/stat")
		if err != nil {
			continue // gone meanwhile
		}
		if p, ok := parseStat(pid, string(b)); ok {
			out = append(out, p)
		}
	}
	return out, nil
}

// parseStat reads /proc/<pid>/stat; the name in brackets may hold spaces
// and brackets itself. Clock ticks are 1/100 s on every Linux we run on.
func parseStat(pid int, s string) (procInfo, bool) {
	i, j := strings.IndexByte(s, '('), strings.LastIndexByte(s, ')')
	if i < 0 || j < i {
		return procInfo{}, false
	}
	f := strings.Fields(s[j+1:])
	if len(f) < 22 || f[0] == "Z" {
		return procInfo{}, false
	}
	num := func(k int) int64 { n, _ := strconv.ParseInt(f[k], 10, 64); return n }
	return procInfo{pid: pid, ppid: int(num(1)), name: s[i+1 : j], cpu: float64(num(11)+num(12)) / 100,
		start: num(19), rss: float64(num(21)) * float64(os.Getpagesize()) / (1 << 20)}, true
}

func fillMemory(ps []procInfo) error {
	for i := range ps {
		b, err := os.ReadFile(fmt.Sprintf("/proc/%d/smaps_rollup", ps[i].pid))
		if err != nil {
			if _, gone := os.Stat(fmt.Sprintf("/proc/%d", ps[i].pid)); gone == nil && os.IsPermission(err) {
				// A process that made itself undumpable: its RSS.
				ps[i].mem = ps[i].rss
			}
			continue
		}
		ps[i].mem = kbLine(b, "Pss:") / 1024
		ps[i].rss = kbLine(b, "Rss:") / 1024
	}
	return nil
}

func kbLine(b []byte, key string) float64 {
	for _, l := range bytes.Split(b, []byte("\n")) {
		if f := strings.Fields(string(l)); len(f) >= 2 && f[0] == key {
			v, _ := strconv.ParseFloat(f[1], 64)
			return v
		}
	}
	return 0
}

func interrupt(p *os.Process) { _ = p.Signal(syscall.SIGTERM) }

// closeWindow sends what a click on the close button sends.
func closeWindow() error {
	out, err := exec.Command("wmctrl", "-c", "Linker").CombinedOutput()
	if err != nil {
		return fmt.Errorf("wmctrl: %v %s", err, bytes.TrimSpace(out))
	}
	return nil
}

func screenshot(path string) error {
	if out, err := exec.Command("import", "-window", "root", path).CombinedOutput(); err != nil {
		return fmt.Errorf("import: %v %s", err, bytes.TrimSpace(out))
	}
	return fileSaved(path)
}

func cpuModel() string {
	b, _ := os.ReadFile("/proc/cpuinfo")
	for _, l := range strings.Split(string(b), "\n") {
		if k, v, ok := strings.Cut(l, ":"); ok && strings.TrimSpace(k) == "model name" {
			return strings.TrimSpace(v)
		}
	}
	return "unknown CPU"
}
