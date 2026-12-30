package linkerkit

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/core/singbox"
)

// PerfFile, in the shared directory, holds the tunnel's last hour of
// samples (core.PerfSamples), so they outlive the tunnel: iOS ends a
// Packet Tunnel that goes over its memory limit without warning, and that
// is the moment the samples are wanted for. It names no site or address.
const PerfFile = "perf-samples.json"

// How often the tunnel saves its samples: every 5 minutes, at once when
// the heap nears the limit (at most once a minute), and when it sleeps or
// stops. Never on every sample: a write every 10 seconds costs battery.
const (
	perfSaveEvery = 5 * time.Minute
	perfSaveNear  = time.Minute
)

// perfSaver writes the core's samples to PerfFile.
type perfSaver struct {
	path string
	rec  *core.PerfRecorder

	mu   sync.Mutex
	last time.Time
}

// startPerf loads the samples an earlier tunnel saved and saves this
// one's as they come.
func startPerf(dir string, c *singbox.Core) *perfSaver {
	s := &perfSaver{path: filepath.Join(dir, PerfFile), rec: c.Perf()}
	if old, err := ReadPerfFile(s.path); err == nil {
		s.rec.Load(old)
	}
	s.last = time.Now()
	s.rec.OnSample = s.onSample
	return s
}

func (s *perfSaver) onSample(p core.PerfSample) {
	s.mu.Lock()
	since := time.Since(s.last)
	due := since >= perfSaveEvery || (p.NearLimit && since >= perfSaveNear)
	s.mu.Unlock()
	if due {
		s.save()
	}
}

// save writes the samples now (a temporary file renamed over the old one,
// so a tunnel ended mid-write leaves the previous file).
func (s *perfSaver) save() {
	if s == nil {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.last = time.Now()
	b, err := json.Marshal(s.rec.Samples())
	if err != nil {
		return
	}
	tmp := s.path + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return
	}
	_ = os.Rename(tmp, s.path)
}

// ReadPerfFile reads samples a tunnel saved (PerfFile).
func ReadPerfFile(path string) (core.PerfSamples, error) {
	var p core.PerfSamples
	b, err := os.ReadFile(path)
	if err != nil {
		return p, err
	}
	err = json.Unmarshal(b, &p)
	return p, err
}
