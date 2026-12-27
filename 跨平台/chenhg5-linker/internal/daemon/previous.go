package daemon

import (
	"encoding/json"
	"os"
	"path/filepath"
	"time"

	"github.com/chenhg5/linker/internal/update"
	"github.com/chenhg5/linker/internal/version"
)

// keepPrevious is how long the Linker an update replaced stays on disk
// for going back (docs/design/update-channels-rollback.md).
var keepPrevious = 30 * 24 * time.Hour

// previousInfo describes the previous copy (update.PreviousDir): the
// version it is, the release that replaced it, when, and the backup of
// the profile saved just before.
type previousInfo struct {
	Version string    `json:"version"`
	To      string    `json:"to"`
	Backup  string    `json:"backup,omitempty"`
	At      time.Time `json:"at"`
	// File is the kept app (Linker.app.previous, the .exe or the
	// AppImage) in the previous folder; set once the update is known to
	// have happened. SHA256 is its checksum (a file; a macOS app's
	// signature is checked instead), checked before going back.
	File   string `json:"file,omitempty"`
	SHA256 string `json:"sha256,omitempty"`
}

// previous.json describes the copy kept; previous.pending.json is written
// before an update and becomes previous.json once the new Linker starts.
func (s *Service) previousPath() string { return filepath.Join(s.updatesDir(), "previous.json") }
func (s *Service) pendingPath() string  { return filepath.Join(s.updatesDir(), "previous.pending.json") }

func readPrevious(path string) (previousInfo, error) {
	var p previousInfo
	b, err := os.ReadFile(path)
	if err == nil {
		err = json.Unmarshal(b, &p)
	}
	return p, err
}

func writePrevious(path string, p previousInfo) error {
	b, err := json.MarshalIndent(p, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	return writeFileSynced(path, b)
}

// beforeUpdate runs just before an update installs: it saves a backup of
// the profile (the person can go back to it with the version, if the newer
// one changes it) and notes what the installer is about to keep.
func (s *Service) beforeUpdate(to string) { s.beforeInstall(to, "before updating to "+to) }

// beforeInstall is beforeUpdate for installing version to, with the
// backup's reason.
func (s *Service) beforeInstall(to, reason string) {
	s.mu.Lock()
	b, err := s.saveBackupLocked(reason)
	s.mu.Unlock()
	p := previousInfo{Version: version.Version, To: to, At: s.now()}
	if err == nil {
		p.Backup = b.ID
	} else {
		s.event("update", "the profile could not be backed up before the update: %v", err)
	}
	if err := writePrevious(s.pendingPath(), p); err != nil {
		s.event("update", "going back to %s will not be possible: %v", version.Version, err)
	}
}

// settlePrevious runs when Linker starts. After an update, the installer
// has kept the Linker it replaced (or not: no room, or it failed): the
// note written before the update describes it from now on. A copy older
// than keepPrevious, or one that is gone, is forgotten.
func (s *Service) settlePrevious() {
	if s.home == "" || s.mobile() {
		return
	}
	if s.shared != nil {
		// The kept copy is the computer's (SharedInstall.Previous); this
		// person keeps only the note with their backup from before.
		if p, err := readPrevious(s.pendingPath()); err == nil {
			os.Remove(s.pendingPath())
			if p.Version != version.Version {
				writePrevious(s.previousPath(), p)
			}
		}
		return
	}
	dir := update.PreviousDir(s.updatesDir())
	if p, err := readPrevious(s.pendingPath()); err == nil {
		os.Remove(s.pendingPath())
		if p.Version != version.Version { // the update happened
			if p.File = onlyEntry(dir); p.File != "" {
				p.SHA256, _ = update.FileSum(filepath.Join(dir, p.File))
				writePrevious(s.previousPath(), p)
			} else {
				os.Remove(s.previousPath())
				s.event("update", "Linker %s was not kept (not enough disk space, or it could not be moved), so going back to it needs a download", p.Version)
			}
		}
	}
	p, err := readPrevious(s.previousPath())
	if err != nil {
		if os.IsNotExist(err) {
			os.RemoveAll(dir) // kept by an update that left no note
		}
		return
	}
	if p.Version == version.Version || p.File == "" || onlyEntry(dir) != p.File || s.now().Sub(p.At) > keepPrevious {
		os.Remove(s.previousPath())
		os.RemoveAll(dir)
	}
}

// onlyEntry is the name of the one file or folder in dir, or "".
func onlyEntry(dir string) string {
	entries, err := os.ReadDir(dir)
	if err != nil || len(entries) != 1 {
		return ""
	}
	return entries[0].Name()
}
