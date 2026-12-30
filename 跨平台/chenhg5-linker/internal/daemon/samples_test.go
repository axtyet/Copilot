package daemon

import (
	"archive/zip"
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/core"
)

type perfCore struct {
	fakeCore
	got core.PerfSamples
	err error
}

func (c perfCore) PerfSamples() (core.PerfSamples, error) { return c.got, c.err }

// The samples come from the core's process; when it does not answer, from
// the file it saved (the phone's VPN), marked saved; with neither, a
// reason. The report carries them, and its zip has perf-samples.json.
func TestSamples(t *testing.T) {
	dns := 12
	live := core.PerfSamples{IntervalSeconds: 10, LimitBytes: 45 << 20, Samples: []core.PerfSample{{At: time.Unix(1000, 0).UTC(), Used: 30 << 20, DNSMS: &dns}}}
	home := t.TempDir()
	file := filepath.Join(home, "perf-samples.json")
	on := true
	pc := &perfCore{fakeCore: fakeCore{on: &on}, got: live}
	s, err := New(Config{Home: home, Core: pc, SystemProxy: nopProxy{}, PerfFile: file})
	if err != nil {
		t.Fatal(err)
	}

	got := s.Samples()
	if !got.Available || got.Saved || len(got.Samples) != 1 || *got.Samples[0].DNSMS != 12 || got.LimitBytes != 45<<20 {
		t.Fatalf("live: %+v", got)
	}
	d := s.Diagnostics()
	if d.Samples == nil || len(d.Samples.Samples) != 1 {
		t.Fatalf("report: %+v", d.Samples)
	}
	b, err := DiagnosticsZip(d)
	if err != nil {
		t.Fatal(err)
	}
	z, err := zip.NewReader(bytes.NewReader(b), int64(len(b)))
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, f := range z.File {
		found = found || f.Name == "perf-samples.json"
	}
	if !found {
		t.Fatal("no perf-samples.json in the zip")
	}

	pc.err = errors.New("dial unix l.sock: connection refused")
	if got := s.Samples(); got.Available || got.Reason == "" || got.Samples == nil {
		t.Fatalf("nothing saved: %+v", got)
	}
	saved, _ := json.Marshal(live)
	if err := os.WriteFile(file, saved, 0o600); err != nil {
		t.Fatal(err)
	}
	if got := s.Samples(); !got.Available || !got.Saved || len(got.Samples) != 1 {
		t.Fatalf("saved: %+v", got)
	}
	// The JSON shape the apps read.
	js, _ := json.Marshal(s.Samples())
	var m map[string]any
	_ = json.Unmarshal(js, &m)
	for _, k := range []string{"available", "saved", "interval_seconds", "limit_bytes", "samples"} {
		if _, ok := m[k]; !ok {
			t.Errorf("no %q in %s", k, js)
		}
	}
}
