package main

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"syscall"
)

const (
	detachedWeb = true
	memMeaning  = "physical footprint, the Memory column of Activity Monitor"
)

func listProcs() ([]procInfo, error) {
	out, err := exec.Command("ps", "-axo", "pid=,ppid=,rss=,time=,lstart=,comm=").Output()
	if err != nil {
		return nil, fmt.Errorf("ps: %w", err)
	}
	ps := parsePS(string(out))
	for i := range ps {
		ps[i].owner = responsible(ps[i].pid)
	}
	return ps, nil
}

func fillMemory(ps []procInfo) error {
	out, err := exec.Command("top", "-l", "1", "-stats", "pid,mem").Output()
	if err != nil {
		return fmt.Errorf("top: %w", err)
	}
	mem := parseTop(string(out))
	for i := range ps {
		ps[i].mem = mem[ps[i].pid]
	}
	return nil
}

func interrupt(p *os.Process) { _ = p.Signal(syscall.SIGTERM) }

// Closing another app's window needs the Accessibility permission.
func closeWindow() error { return errNoClose }

func screenshot(path string) error {
	if out, err := exec.Command("screencapture", "-x", path).CombinedOutput(); err != nil {
		return fmt.Errorf("screencapture: %v %s", err, bytes.TrimSpace(out))
	}
	return fileSaved(path)
}

func cpuModel() string {
	out, _ := exec.Command("sysctl", "-n", "machdep.cpu.brand_string").Output()
	if s := strings.TrimSpace(string(out)); s != "" {
		return s
	}
	return "unknown CPU"
}
