package wininstall

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/chenhg5/linker/internal/update"
)

// Updating the all-users program (docs/design-windows-all-users.md,
// "Updates" and "Going back"). Each person's Linker downloads and checks
// the update as always, then starts the installed program elevated with
// ApplyUpdateArgs. That step trusts nothing it is handed: it copies the
// file into its own staging folder, checks the copy against a SHA256SUMS
// it fetches itself, installs only a newer version, and keeps the one it
// replaced for going back (RollbackArgs), which every account can see.

// Arguments of the elevated update steps.
const (
	applyUpdateArg    = "--apply-update"
	versionArg        = "--version"
	proxyArg          = "--proxy"
	rollbackArg       = "--rollback"
	forgetPreviousArg = "--forget-previous"
)

// More exit codes of the elevated steps (beside ExitOK ... ExitUnsafeFolder).
const (
	ExitChecksum   = 6 // the update does not match its release's SHA256SUMS
	ExitNotNewer   = 7 // the update is not newer than the installed Linker
	ExitNoPrevious = 8 // no previous version is kept, or it is damaged
)

// UpdateStep is what an elevated update command line asks for.
type UpdateStep int

const (
	NoUpdateStep   UpdateStep = iota
	StepApply                 // install File, which should be Version
	StepRollback              // go back to the kept previous version
	StepForgetPrev            // remove the kept previous version
)

// UpdateArgs is a parsed elevated update command line.
type UpdateArgs struct {
	Step    UpdateStep
	File    string
	Version string
	// Proxy is the person's Linker on this computer (host:port on
	// loopback), tried before a direct connection to fetch SHA256SUMS, as
	// their Linker downloads updates. HTTPS still checks github.com.
	Proxy string
}

// ApplyUpdateArgs installs file (the downloaded update, which should be
// version) for all users; proxy may be "".
func ApplyUpdateArgs(file, version, proxy string) []string {
	args := []string{applyUpdateArg, file, versionArg, version}
	if proxy != "" {
		args = append(args, proxyArg, proxy)
	}
	return args
}

// RollbackArgs goes back to the kept previous version for all users.
func RollbackArgs() []string { return []string{rollbackArg} }

// ForgetPreviousArgs removes the kept previous version.
func ForgetPreviousArgs() []string { return []string{forgetPreviousArg} }

// ParseUpdateArgs reads an elevated update command line. A step it cannot
// read fully is an error; other command lines are NoUpdateStep.
func ParseUpdateArgs(args []string) (UpdateArgs, error) {
	var a UpdateArgs
	switch {
	case containsArg(args, applyUpdateArg):
		a.Step = StepApply
		a.File, a.Version = argValue(args, applyUpdateArg), argValue(args, versionArg)
		// The file is judged by the step itself (openUpdateFile), after
		// the versions, so every file that cannot be used gets one answer,
		// ExitChecksum, a command line included.
		if a.File == "" || !releaseTag.MatchString(a.Version) {
			return a, errors.New("--apply-update needs the update's path and --version vX.Y.Z")
		}
		if p := argValue(args, proxyArg); p != "" {
			if !loopbackAddr(p) {
				return a, errors.New("--proxy must be a loopback host:port")
			}
			a.Proxy = p
		}
	case containsArg(args, rollbackArg):
		a.Step = StepRollback
	case containsArg(args, forgetPreviousArg):
		a.Step = StepForgetPrev
	}
	return a, nil
}

// localDrivePath reports whether p is a full path that starts with a
// drive letter (C:\...). Paths that start with \\ (network shares, device
// and \\?\ paths) are refused: only local files are accepted, and the
// Windows step also checks that the drive is a fixed one.
func localDrivePath(p string) bool {
	if len(p) < 4 || p[1] != ':' || (p[2] != '\\' && p[2] != '/') {
		return false
	}
	c := p[0] | 0x20
	if c < 'a' || c > 'z' {
		return false
	}
	for _, part := range strings.FieldsFunc(p[3:], func(r rune) bool { return r == '\\' || r == '/' }) {
		if part == ".." || strings.ContainsAny(part, ":*?\"<>|") {
			return false
		}
	}
	return true
}

// LoopbackProxy is the address the elevated step dials to reach a Linker
// listening on listen: its port on 127.0.0.1 when it listens on every
// address (0.0.0.0, ::), which cannot be dialled on Windows; "" when
// listen is not on this computer.
func LoopbackProxy(listen string) string {
	host, port, err := net.SplitHostPort(listen)
	if err != nil {
		return ""
	}
	if ip := net.ParseIP(host); host == "" || (ip != nil && ip.IsUnspecified()) {
		listen = net.JoinHostPort("127.0.0.1", port)
	}
	if !loopbackAddr(listen) {
		return ""
	}
	return listen
}

// loopbackAddr reports whether addr is host:port on this computer's
// loopback.
func loopbackAddr(addr string) bool {
	host, port, err := net.SplitHostPort(addr)
	if err != nil || port == "" {
		return false
	}
	if n, err := strconv.Atoi(port); err != nil || n <= 0 || n > 65535 {
		return false
	}
	if host == "localhost" {
		return true
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

func argValue(args []string, name string) string {
	for i, a := range args {
		if a == name && i+1 < len(args) {
			return args[i+1]
		}
	}
	return ""
}

// releaseTag is a release's version as the update steps take it.
var releaseTag = regexp.MustCompile(`^v[0-9]+\.[0-9]+\.[0-9]+$`)

// updateFileTag reads the version from a downloaded update's name
// (Linker_v1.2.3_windows_amd64.exe), or "".
var updateFileTag = regexp.MustCompile(`^Linker_(v[0-9]+\.[0-9]+\.[0-9]+)_windows_[a-z0-9]+\.exe$`)

// UpdateFileVersion is the version a downloaded update's file name says,
// or "". The elevated step checks the file itself; this only says which
// release to check it against.
func UpdateFileVersion(path string) string {
	m := updateFileTag.FindStringSubmatch(filepath.Base(path))
	if m == nil {
		return ""
	}
	return m[1]
}

// StagingDir is where the elevated update step copies the update before
// checking and installing it.
func (m MachineLayout) StagingDir() string { return filepath.Join(m.StateDir(), "staging") }

// PreviousDir holds the all-users Linker an update replaced, for going
// back: previous.noindex\Linker.exe.
func (m MachineLayout) PreviousDir() string { return filepath.Join(m.StateDir(), "previous.noindex") }

// PreviousNote describes it: previous.json, written by the elevated step.
func (m MachineLayout) PreviousNote() string { return filepath.Join(m.StateDir(), "previous.json") }

// MachinePrevious is previous.json: the version kept, the one that
// replaced it, when, and the kept program's SHA-256, checked before
// going back.
type MachinePrevious struct {
	Version string    `json:"version"`
	To      string    `json:"to"`
	At      time.Time `json:"at"`
	SHA256  string    `json:"sha256"`
}

// ReadPrevious reads the note on the kept previous version. It is an
// error when the note or the kept program is missing.
func (m MachineLayout) ReadPrevious() (MachinePrevious, error) {
	var p MachinePrevious
	if !m.Valid() {
		return p, os.ErrNotExist
	}
	b, err := os.ReadFile(m.PreviousNote())
	if err != nil {
		return p, err
	}
	if err := json.Unmarshal(b, &p); err != nil {
		return p, err
	}
	if p.Version == "" || p.SHA256 == "" {
		return p, os.ErrNotExist
	}
	if _, err := os.Stat(filepath.Join(m.PreviousDir(), ExeName)); err != nil {
		return p, err
	}
	return p, nil
}

func (m MachineLayout) writePrevious(p MachinePrevious) error {
	b, err := json.MarshalIndent(p, "", "  ")
	if err != nil {
		return err
	}
	tmp := m.PreviousNote() + ".tmp"
	if err := os.WriteFile(tmp, b, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, m.PreviousNote())
}

// forgetPrevious removes the kept version and its note.
func (m MachineLayout) forgetPrevious() error {
	err := os.Remove(m.PreviousNote())
	if err != nil && !os.IsNotExist(err) {
		return err
	}
	return os.RemoveAll(m.PreviousDir())
}

// updateMessage is what the person is told for the update steps' codes.
func updateMessage(code uint32) string {
	switch code {
	case ExitChecksum:
		return "The downloaded update could not be used or does not match the checksum published with its release, so it was not installed. Download it again."
	case ExitNotNewer:
		return "This update is not newer than the Linker installed for everyone on this computer."
	case ExitNoPrevious:
		return "No previous version of Linker is kept for the version installed on this computer, or the kept copy is damaged."
	}
	return ""
}

// errNotNewer: the update is not newer than the installed Linker
// (ExitNotNewer).
var errNotNewer = errors.New("the update is not newer than the installed Linker")

// updateVersions checks an update to version want over the installed
// version have, before the file is looked at: errNotNewer when want is
// not newer, and a plain error when either is not a release version, so
// a version that cannot be read is never taken for an older one.
func updateVersions(have, want string) error {
	if _, ok := update.Parse(have); !ok {
		return fmt.Errorf("the installed Linker's version cannot be read (%q)", have)
	}
	if _, ok := update.Parse(want); !ok {
		return fmt.Errorf("%q is not a release version", want)
	}
	if !update.Newer(have, want) {
		return fmt.Errorf("%w (%s is installed)", errNotNewer, have)
	}
	return nil
}

// SameVersion compares versions written with or without the leading v.
func SameVersion(a, b string) bool {
	return strings.TrimPrefix(a, "v") == strings.TrimPrefix(b, "v")
}
