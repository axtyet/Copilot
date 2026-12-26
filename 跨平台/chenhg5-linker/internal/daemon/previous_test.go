package daemon

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/update"
	"github.com/chenhg5/linker/internal/version"
)

func newPreviousService(t *testing.T) *Service {
	t.Helper()
	s, err := New(Config{Home: t.TempDir(), Core: nopCore{}, SystemProxy: nopProxy{}})
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func keptCopy(t *testing.T, s *Service, name string) {
	t.Helper()
	dir := update.PreviousDir(s.updatesDir())
	os.MkdirAll(dir, 0o700)
	if err := os.WriteFile(filepath.Join(dir, name), []byte("old Linker"), 0o700); err != nil {
		t.Fatal(err)
	}
}

func hasEventText(s *Service, text string) bool {
	for _, e := range s.Events(100).Events {
		if strings.Contains(e.Text, text) {
			return true
		}
	}
	return false
}

// TestBeforeUpdateBacksUpTheProfile: an update first saves a backup and
// notes what it replaces.
func TestBeforeUpdateBacksUpTheProfile(t *testing.T) {
	s := newPreviousService(t)
	s.beforeUpdate("v9.9.9")
	p, err := readPrevious(s.pendingPath())
	if err != nil || p.Version != version.Version || p.To != "v9.9.9" || p.Backup == "" {
		t.Fatalf("note %+v, %v", p, err)
	}
	list, err := s.ListBackups()
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, b := range list.Backups {
		found = found || (b.ID == p.Backup && b.Reason == "before updating to v9.9.9")
	}
	if !found {
		t.Errorf("no backup %s in %+v", p.Backup, list.Backups)
	}
}

// TestSettlePrevious: what a starting Linker makes of the update notes
// and the copy kept.
func TestSettlePrevious(t *testing.T) {
	t.Run("an update kept the copy", func(t *testing.T) {
		s := newPreviousService(t)
		writePrevious(s.pendingPath(), previousInfo{Version: "v0.0.1", To: version.Version, Backup: "b1", At: s.now()})
		keptCopy(t, s, "Linker.exe")
		s.settlePrevious()
		p, err := readPrevious(s.previousPath())
		if err != nil || p.Version != "v0.0.1" || p.File != "Linker.exe" || p.Backup != "b1" || len(p.SHA256) != 64 {
			t.Fatalf("%+v, %v", p, err)
		}
		if _, err := os.Stat(s.pendingPath()); !os.IsNotExist(err) {
			t.Error("the pending note is left")
		}
		s.settlePrevious() // a later start keeps it
		if _, err := readPrevious(s.previousPath()); err != nil {
			t.Error(err)
		}
	})
	t.Run("an update kept nothing", func(t *testing.T) {
		s := newPreviousService(t)
		writePrevious(s.pendingPath(), previousInfo{Version: "v0.0.1", To: version.Version, At: s.now()})
		s.settlePrevious()
		if _, err := os.Stat(s.previousPath()); !os.IsNotExist(err) {
			t.Error("a note without a copy")
		}
		if !hasEventText(s, "Linker v0.0.1 was not kept") {
			t.Errorf("events %+v", s.Events(10).Events)
		}
	})
	t.Run("the update did not happen", func(t *testing.T) {
		s := newPreviousService(t)
		writePrevious(s.previousPath(), previousInfo{Version: "v0.0.1", To: version.Version, At: s.now(), File: "Linker.exe"})
		keptCopy(t, s, "Linker.exe")
		writePrevious(s.pendingPath(), previousInfo{Version: version.Version, To: "v9.9.9", At: s.now()})
		s.settlePrevious()
		p, err := readPrevious(s.previousPath())
		if err != nil || p.Version != "v0.0.1" {
			t.Errorf("the copy kept before was lost: %+v, %v", p, err)
		}
	})
	t.Run("too old", func(t *testing.T) {
		s := newPreviousService(t)
		writePrevious(s.previousPath(), previousInfo{Version: "v0.0.1", At: s.now().Add(-keepPrevious - time.Hour), File: "Linker.exe"})
		keptCopy(t, s, "Linker.exe")
		s.settlePrevious()
		if _, err := os.Stat(update.PreviousDir(s.updatesDir())); !os.IsNotExist(err) {
			t.Error("an expired copy stayed")
		}
		if _, err := os.Stat(s.previousPath()); !os.IsNotExist(err) {
			t.Error("its note stayed")
		}
	})
	t.Run("a copy with no note", func(t *testing.T) {
		s := newPreviousService(t)
		keptCopy(t, s, "Linker.exe")
		s.settlePrevious()
		if _, err := os.Stat(update.PreviousDir(s.updatesDir())); !os.IsNotExist(err) {
			t.Error("a copy nobody can name stayed")
		}
	})
}
