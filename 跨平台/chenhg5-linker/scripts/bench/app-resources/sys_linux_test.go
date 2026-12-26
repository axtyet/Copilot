package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"
)

func TestParseStat(t *testing.T) {
	p, ok := parseStat(7, "7 (a) b (c) S 3 7 7 0 -1 4194560 100 0 0 0 150 50 0 0 20 0 5 0 12345 1000000 256 18446744073709551615 1")
	if !ok || p.ppid != 3 || p.name != "a) b (c" || p.cpu != 2 || p.start != 12345 || p.rss != 256*float64(os.Getpagesize())/(1<<20) {
		t.Errorf("%v %+v", ok, p)
	}
	if _, ok := parseStat(7, "7 (x) Z 3 7 7 0 -1 4194560 100 0 0 0 150 50 0 0 20 0 5 0 12345 1000000 256 1"); ok {
		t.Error("a zombie counts")
	}
}

func TestMeasureSelf(t *testing.T) {
	m := &meter{root: os.Getpid(), before: map[int]bool{}, known: map[int]int64{}}
	s, err := m.measure(200*time.Millisecond, 100*time.Millisecond, func() error { return nil })
	if err != nil || s.Procs < 1 || s.Mem <= 0 || s.RSS < s.Mem || s.WebProcs != 0 {
		t.Errorf("%+v %v", s, err)
	}
}

// An AppImage's runtime ends at once on SIGTERM; the app inside takes a
// moment and holds the API's port until then. The next start must wait.
func TestStopWaitsForTheAppInside(t *testing.T) {
	m := newMeter()
	pidFile := filepath.Join(t.TempDir(), "pid")
	cmd := exec.Command("sh", "-c", `sh -c 'trap "sleep 1; exit" TERM; echo $$ > "$0"; while :; do sleep 0.05; done' "$0" & wait`, pidFile)
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	a := &linkerApp{cmd: cmd, done: make(chan struct{})}
	go func(done chan struct{}) { _ = cmd.Wait(); close(done) }(a.done)
	m.root = cmd.Process.Pid
	var inside int
	for end := time.Now().Add(10 * time.Second); inside == 0 && time.Now().Before(end); time.Sleep(10 * time.Millisecond) {
		b, _ := os.ReadFile(pidFile)
		inside, _ = strconv.Atoi(strings.TrimSpace(string(b)))
	}
	if inside == 0 {
		t.Fatal("the app inside did not start")
	}
	a.stop(m)
	ps, err := listProcs() // without zombies
	if err != nil || slices.ContainsFunc(ps, func(p procInfo) bool { return p.pid == inside }) {
		t.Error("stop returned while the app inside still runs")
	}
}
