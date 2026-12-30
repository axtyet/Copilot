package daemon

import (
	"encoding/json"
	"errors"
	"os"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core"
)

// Samples is GET /v1/diagnostics/samples: the core process's last hour
// (core.PerfRecorder), or what it saved last when it does not answer.
func (s *Service) Samples() api.DiagSamples {
	out := api.DiagSamples{PerfSamples: core.PerfSamples{IntervalSeconds: int(core.PerfInterval.Seconds()), Samples: []core.PerfSample{}}}
	var err error
	if p, ok := s.core.(core.PerfSampler); ok {
		var got core.PerfSamples
		if got, err = p.PerfSamples(); err == nil {
			out.Available, out.PerfSamples = true, got
			if out.Samples == nil {
				out.Samples = []core.PerfSample{}
			}
			return out
		}
	} else {
		err = errors.New("this core records no samples")
	}
	if s.perfFile != "" {
		if saved, ferr := readPerfFile(s.perfFile); ferr == nil {
			out.Available, out.Saved, out.PerfSamples = true, true, saved
			if out.Samples == nil {
				out.Samples = []core.PerfSample{}
			}
			return out
		}
	}
	out.Reason = samplesReason(err)
	return out
}

func samplesReason(err error) string {
	switch {
	case err == nil:
		return "no samples"
	case errors.Is(err, core.ErrNotRunning):
		return "Linker is not running"
	}
	return "the core did not answer: " + err.Error()
}

func readPerfFile(path string) (core.PerfSamples, error) {
	var p core.PerfSamples
	b, err := os.ReadFile(path)
	if err != nil {
		return p, err
	}
	err = json.Unmarshal(b, &p)
	return p, err
}
