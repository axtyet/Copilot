package helper

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"time"

	"github.com/chenhg5/linker/internal/netaudit"
)

func networkSessionPath(dir string) string { return filepath.Join(dir, "network-session.json") }
func readSession(dir string) (*netaudit.Session, error) {
	b, err := os.ReadFile(networkSessionPath(dir))
	if err != nil {
		return nil, err
	}
	var s netaudit.Session
	err = json.Unmarshal(b, &s)
	if err == nil && s.StartedAt.IsZero() {
		err = errors.New("invalid network session record")
	}
	return &s, err
}
func networkSnapshot() netaudit.Snapshot {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	return netaudit.SnapshotNow(ctx)
}

// beginNetwork records observations, not ownership of every concurrent change.
func beginNetwork(dir string) error {
	if runtime.GOOS != "darwin" {
		return nil
	}
	if s, err := readSession(dir); err == nil && s.StoppedAt == nil {
		return nil
	} else if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return savePrivate(networkSessionPath(dir), &netaudit.Session{StartedAt: time.Now().UTC(), Before: networkSnapshot()})
}
func activeNetwork(dir string) error {
	if runtime.GOOS != "darwin" {
		return nil
	}
	s, err := readSession(dir)
	if err != nil {
		return err
	}
	snap := networkSnapshot()
	s.Active = &snap
	return savePrivate(networkSessionPath(dir), s)
}
func finishNetwork(dir string) error {
	if runtime.GOOS != "darwin" {
		return nil
	}
	s, err := readSession(dir)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if s.StoppedAt != nil {
		return nil
	}
	snap := networkSnapshot()
	now := time.Now().UTC()
	s.After = &snap
	s.StoppedAt = &now
	s.Residuals = networkResiduals(*s)
	return savePrivate(networkSessionPath(dir), s)
}

// Candidate interfaces must be absent before start, present while active, and
// match a configured Linker address. Even then, attribution remains inferred.
func networkResiduals(s netaudit.Session) []netaudit.Finding {
	out := []netaudit.Finding{}
	if s.Active == nil || s.After == nil {
		return out
	}
	old := map[string]bool{}
	for _, in := range s.Before.Interfaces {
		old[in.Name] = true
	}
	candidates := map[string]bool{}
	for _, in := range s.Active.Interfaces {
		if !old[in.Name] && in.Owner == "Linker" {
			candidates[in.Name] = true
		}
	}
	for _, in := range s.After.Interfaces {
		if candidates[in.Name] && in.Owner == "Linker" {
			out = append(out, netaudit.Finding{ID: "candidate_interface_remains", Severity: "warning", Summary: "An interface matching the Linker session still exists after stop; inspect before removing it.", Evidence: []string{in.Name}})
		}
	}
	if len(s.Before.Errors)+len(s.Active.Errors)+len(s.After.Errors) > 0 {
		out = append(out, netaudit.Finding{ID: "incomplete_session", Severity: "warning", Summary: "Some session snapshots are incomplete; full restoration cannot be verified."})
	}
	return out
}

// NetworkState is served only through the helper's owner-checked Unix socket.
func (f *filtered) NetworkState() (json.RawMessage, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	v := netaudit.Changes{}
	if b, err := os.ReadFile(dnsReportPath(f.dir)); err == nil {
		var d netaudit.DNSChanges
		if err = json.Unmarshal(b, &d); err != nil {
			return nil, err
		}
		v.DNS = &d
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	if s, err := readSession(f.dir); err == nil {
		v.Session = s
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	return json.Marshal(v)
}
