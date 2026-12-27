package daemon

import (
	"errors"
	"os"
	"strings"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/elevation"
	"github.com/chenhg5/linker/internal/version"
)

// SharedInstall is a desktop app installed once for every account of the
// computer (Windows, installed for everyone: docs/design-windows-all-users.md).
// Its program is replaced, and the version an update replaced is kept, by
// a step that asks for administrator rights; each person's Linker only
// downloads updates and asks for them. The app sets it.
type SharedInstall interface {
	// Previous is the version kept for going back, and when an update
	// replaced it.
	Previous() (version string, at time.Time, ok bool)
	// Rollback goes back to it and restarts Linker, asking for
	// administrator rights (elevation.ErrCancelled when refused).
	Rollback() error
	// ForgetPrevious removes it, asking for administrator rights.
	ForgetPrevious() error
	// Installed is the installed program's version: newer than this
	// Linker once another account has updated it.
	Installed() string
}

// sameVersion compares versions written with or without the leading v.
func sameVersion(a, b string) bool {
	return strings.TrimPrefix(a, "v") == strings.TrimPrefix(b, "v")
}

// sharedPrevious is keptPrevious for a shared install: the kept version
// is the computer's; the backup saved before the update, when this person
// installed it, is theirs.
func (s *Service) sharedPrevious() (previousInfo, error) {
	v, at, ok := s.shared.Previous()
	if !ok || sameVersion(v, version.Version) {
		return previousInfo{}, os.ErrNotExist
	}
	p := previousInfo{Version: v, At: at}
	if note, err := readPrevious(s.previousPath()); err == nil && sameVersion(note.Version, v) {
		p.Backup = note.Backup
	}
	return p, nil
}

// adminError is an install step's error, with reason admin.cancelled when
// the administrator prompt was dismissed or refused.
func adminError(err error, suggestion, format string, a ...any) error {
	e := errorf(api.CodeInternal, suggestion, format, a...)
	if errors.Is(err, elevation.ErrCancelled) {
		e = errorf(api.CodeUnavailable, "an administrator of this computer approves it; nothing changed", "administrator rights were not granted")
		return reason(e, api.ReasonAdminCancelled)
	}
	return e
}
