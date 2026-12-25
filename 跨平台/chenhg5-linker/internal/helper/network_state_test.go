package helper

import (
	"github.com/chenhg5/linker/internal/netaudit"
	"runtime"
	"testing"
	"time"
)

func TestNormalReloadFinishesTUNJournal(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("macOS network journal")
	}
	dir := t.TempDir()
	if err := savePrivate(networkSessionPath(dir), &netaudit.Session{StartedAt: time.Now().UTC()}); err != nil {
		t.Fatal(err)
	}
	// A normal-mode reload can keep the core in Helper. No DNS backup or
	// real proxy core exists here; only the journal snapshot is read.
	f := &filtered{Core: &fakeCore{}, home: dir, dir: dir, flush: func() {}}
	if err := f.Start([]byte(`{}`)); err != nil {
		t.Fatal(err)
	}
	s, err := readSession(dir)
	if err != nil {
		t.Fatal(err)
	}
	if s.StoppedAt == nil || s.After == nil || !f.Core.Running() {
		t.Fatal("normal Helper reload left TUN session active", s)
	}
}

func TestNetworkResidualsOnlyIdentifySessionCandidates(t *testing.T) {
	old := netaudit.Interface{Name: "utun2", Owner: "Linker", Confidence: "inferred"}
	created := netaudit.Interface{Name: "utun3", Owner: "Linker", Confidence: "inferred"}
	unrelated := netaudit.Interface{Name: "utun4", Owner: "Tailscale", Confidence: "inferred"}
	s := netaudit.Session{Before: netaudit.Snapshot{Interfaces: []netaudit.Interface{old}}, Active: &netaudit.Snapshot{Interfaces: []netaudit.Interface{old, created, unrelated}}, After: &netaudit.Snapshot{Interfaces: []netaudit.Interface{old, unrelated}}}
	if xs := networkResiduals(s); len(xs) != 0 {
		t.Fatal("unrelated interface treated as residual", xs)
	}
	s.After.Interfaces = append(s.After.Interfaces, created)
	xs := networkResiduals(s)
	if len(xs) != 1 || xs[0].ID != "candidate_interface_remains" {
		t.Fatal(xs)
	}
	s.After.Errors = []string{"unavailable"}
	if len(networkResiduals(s)) != 2 {
		t.Fatal("incomplete collection certified")
	}
}
