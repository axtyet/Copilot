//go:build windows

package wininstall

import (
	"bytes"
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"time"
	"unsafe"

	"github.com/Microsoft/go-winio"
	"golang.org/x/sys/windows"

	"github.com/chenhg5/linker/internal/update"
)

// The update steps' failures that have exit codes of their own.
var (
	errNoPrevious = errors.New("no previous version is kept")
)

// sumsFetcher fetches release version's SHA256SUMS (tests supply one).
type sumsFetcher func(version, proxy string) ([]byte, error)

// RunUpdateStep runs an elevated update step (ParseUpdateArgs) for all
// users. The caller exits with ExitCode of the result.
func RunUpdateStep(a UpdateArgs) error {
	if err := CheckElevatedEnv(os.Getenv); err != nil {
		return err
	}
	l := Layout{Machine: DefaultMachineLayout()}
	switch a.Step {
	case StepApply:
		return applyUpdate(l, a, fetchSums)
	case StepRollback:
		return rollbackMachine(l)
	case StepForgetPrev:
		return forgetMachinePrevious(l)
	}
	return errors.New("not an update step")
}

// InstalledVersion is the version of the all-users program, or "".
func InstalledVersion() string {
	l := Layout{Machine: DefaultMachineLayout()}
	if !l.Machine.Valid() {
		return ""
	}
	_, have := l.versions(l.Machine.InstallExe())
	return have
}

// elevatedStep runs f as an elevated update step: with the all-users
// folders checked and held, and what it did written to install.log.
func elevatedStep(l Layout, what string, f func() error) error {
	m := l.Machine
	if !m.Valid() {
		return errors.New("the Program Files and ProgramData folders cannot be found")
	}
	if !windows.GetCurrentProcessToken().IsElevated() {
		return errors.New(what + " for all users needs administrator rights")
	}
	return winio.RunWithPrivilege("SeRestorePrivilege", func() (result error) {
		locks, err := machineFolders(m)
		if err != nil {
			return err
		}
		defer locks.close()
		defer func() { machineLog(m, "%s: %v", what, result) }()
		// Folders below the checked state folder: when there, they must be
		// as Linker made them too.
		for _, d := range []struct {
			path      string
			adminOnly bool
		}{{m.StagingDir(), true}, {m.PreviousDir(), false}} {
			if _, err := os.Lstat(d.path); err == nil {
				h, err := openChecked(d.path, d.adminOnly, false)
				if err != nil {
					return err
				}
				windows.CloseHandle(h)
			}
		}
		return f()
	})
}

// applyUpdate installs the update a.File, which should be release
// a.Version. It copies the file into its own staging folder first and
// checks that copy, the file it installs, against the release's
// SHA256SUMS, fetched here. Only a newer version is installed; the one
// it replaces is kept for going back.
func applyUpdate(l Layout, a UpdateArgs, sums sumsFetcher) error {
	m := l.Machine
	return elevatedStep(l, "update to "+a.Version, func() error {
		_, have := l.versions(m.InstallExe())
		if have == "" {
			return errors.New("Linker is not installed for all users")
		}
		// The versions first: it needs neither the file nor the network.
		if err := updateVersions(have, a.Version); err != nil {
			return err
		}
		in, err := openUpdateFile(a.File)
		if err != nil {
			// One answer for every file that cannot be used, whatever the
			// reason.
			machineLog(m, "the update file: %v", withoutPath(err))
			return fmt.Errorf("the update file cannot be used: %w", update.ErrChecksum)
		}
		defer in.Close()
		staged, err := newStaging(m)
		if err != nil {
			return err
		}
		defer os.RemoveAll(m.StagingDir())
		if err := copyLimited(in, staged, maxUpdateSize); err != nil {
			machineLog(m, "copy the update: %v", withoutPath(err))
			return fmt.Errorf("the update file cannot be used: %w", update.ErrChecksum)
		}
		body, err := sums(a.Version, a.Proxy)
		if err != nil {
			return fmt.Errorf("fetch the release's SHA256SUMS: %w", err)
		}
		want, err := update.Checksum(body, update.AssetName(a.Version, "windows", runtime.GOARCH))
		if err != nil {
			return err
		}
		if got, err := update.FileSum(staged); err != nil || got != want {
			return fmt.Errorf("the update does not match %s's SHA256SUMS: %w", a.Version, update.ErrChecksum)
		}
		return replaceKeeping(l, staged, have, a.Version)
	})
}

// rollbackMachine puts the kept previous version back, once its SHA-256
// matches the note the update step wrote. It takes no file from the
// caller. The version it replaces is kept in turn, so going back can be
// undone too.
func rollbackMachine(l Layout) error {
	m := l.Machine
	return elevatedStep(l, "go back", func() error {
		p, err := m.ReadPrevious()
		if err != nil {
			return fmt.Errorf("%w: %v", errNoPrevious, err)
		}
		_, have := l.versions(m.InstallExe())
		if have == "" || !SameVersion(p.To, have) {
			// Kept by an update to another version than the one installed.
			return fmt.Errorf("%w: nothing is kept for %s", errNoPrevious, have)
		}
		kept := filepath.Join(m.PreviousDir(), ExeName)
		if sum, err := update.FileSum(kept); err != nil || sum != p.SHA256 {
			_ = m.forgetPrevious()
			return fmt.Errorf("%w: the kept copy of %s does not match its checksum", errNoPrevious, p.Version)
		}
		staged, err := newStaging(m)
		if err != nil {
			return err
		}
		defer os.RemoveAll(m.StagingDir())
		if err := copyFile(kept, staged); err != nil {
			return err
		}
		return replaceKeeping(l, staged, have, p.Version)
	})
}

// maxUpdateSize bounds the file an update step copies: a release's
// Linker.exe is far smaller.
const maxUpdateSize = 1 << 30

// newStaging makes an empty staging folder, administrators only (it holds
// the update before it is checked), and returns the staged program's path.
func newStaging(m MachineLayout) (string, error) {
	if err := os.RemoveAll(m.StagingDir()); err != nil {
		return "", err
	}
	h, err := protectedDir(m.StagingDir(), true)
	if err != nil {
		return "", err
	}
	windows.CloseHandle(h)
	return filepath.Join(m.StagingDir(), ExeName), nil
}

// forgetMachinePrevious removes the kept previous version.
func forgetMachinePrevious(l Layout) error {
	return elevatedStep(l, "remove the kept previous version", func() error {
		return l.Machine.forgetPrevious()
	})
}

// replaceKeeping installs staged (version to) over the all-users program
// (version have), keeping the replaced one and noting it in
// previous.json. Without a kept copy (no room) there is no note.
func replaceKeeping(l Layout, staged, have, to string) error {
	m := l.Machine
	if err := update.ReplaceExe(staged, m.InstallExe(), m.PreviousDir()); err != nil {
		return err
	}
	if _, err := os.Lstat(m.PreviousDir()); err == nil {
		if err := secureTree(m.PreviousDir(), false); err != nil {
			machineLog(m, "the replaced %s was not kept: %v", have, err)
			_ = m.forgetPrevious()
			return nil
		}
	}
	kept := filepath.Join(m.PreviousDir(), ExeName)
	sum, err := update.FileSum(kept)
	if err != nil || have == "" {
		_ = m.forgetPrevious()
		return nil
	}
	if err := m.writePrevious(MachinePrevious{Version: have, To: to, At: time.Now().UTC(), SHA256: sum}); err != nil {
		_ = m.forgetPrevious()
		machineLog(m, "the replaced %s was not kept: %v", have, err)
	}
	return nil
}

// fetchSums fetches release version's SHA256SUMS over HTTPS: directly
// first, then through the person's Linker when given. Either way the
// server must prove it is GitHub to a root in the computer's own stores
// (machineRoots), so the route, which the person controls, cannot change
// what is trusted.
func fetchSums(version, proxy string) ([]byte, error) {
	roots, err := machineRoots()
	if err != nil {
		return nil, fmt.Errorf("the computer's root certificates: %w", err)
	}
	clients := []*http.Client{sumsClient(nil, roots)}
	if proxy != "" {
		clients = append(clients, sumsClient(&url.URL{Scheme: "http", Host: proxy}, roots))
	}
	var errs []error
	for _, c := range clients {
		ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
		body, err := update.Fetch(ctx, c, update.SumsURL(version))
		cancel()
		if err == nil {
			return body, nil
		}
		errs = append(errs, err)
	}
	return nil, errors.Join(errs...)
}

// sumsClient is an HTTPS client, through proxy when set, that trusts only
// roots and follows only HTTPS redirects.
func sumsClient(proxy *url.URL, roots *x509.CertPool) *http.Client {
	tr := http.DefaultTransport.(*http.Transport).Clone()
	tr.Proxy = nil
	if proxy != nil {
		tr.Proxy = http.ProxyURL(proxy)
	}
	tr.TLSClientConfig = &tls.Config{RootCAs: roots, MinVersion: tls.VersionTLS12}
	return &http.Client{
		Timeout:   45 * time.Second,
		Transport: tr,
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if req.URL.Scheme != "https" {
				return errors.New("redirected to an address that is not https")
			}
			if len(via) >= 10 {
				return errors.New("too many redirects")
			}
			return nil
		},
	}
}

// machineRoots are the root certificates of the computer (LocalMachine
// ROOT and AuthRoot), which only administrators change. Go's default
// verifier on Windows also trusts the current account's own roots
// (CurrentUser\Root), which that account can add to without
// administrator rights; with RootCAs set, Go checks against this pool
// alone.
func machineRoots() (*x509.CertPool, error) {
	pool := x509.NewCertPool()
	n := 0
	for _, name := range []string{"ROOT", "AuthRoot"} {
		p, err := windows.UTF16PtrFromString(name)
		if err != nil {
			return nil, err
		}
		store, err := windows.CertOpenStore(windows.CERT_STORE_PROV_SYSTEM, 0, 0,
			windows.CERT_SYSTEM_STORE_LOCAL_MACHINE|windows.CERT_STORE_READONLY_FLAG|windows.CERT_STORE_OPEN_EXISTING_FLAG, uintptr(unsafe.Pointer(p)))
		if err != nil {
			if name == "ROOT" {
				return nil, err
			}
			continue
		}
		var cc *windows.CertContext
		for {
			cc, err = windows.CertEnumCertificatesInStore(store, cc)
			if err != nil || cc == nil {
				break
			}
			der := unsafe.Slice(cc.EncodedCert, cc.Length)
			if cert, err := x509.ParseCertificate(bytes.Clone(der)); err == nil {
				pool.AddCert(cert)
				n++
			}
		}
		windows.CertCloseStore(store, 0)
	}
	if n == 0 {
		return nil, errors.New("no root certificates in the computer's stores")
	}
	return pool, nil
}

// openUpdateFile opens the update the caller names, once, and checks the
// open file: a regular file of at most maxUpdateSize on a fixed local
// drive, reached through no link. Only local files are accepted, so the
// elevated step never connects anywhere to read it.
func openUpdateFile(path string) (*os.File, error) {
	if !localDrivePath(path) {
		return nil, errors.New("not a full path on a local drive")
	}
	root, err := windows.UTF16PtrFromString(path[:3])
	if err != nil {
		return nil, err
	}
	if windows.GetDriveType(root) != windows.DRIVE_FIXED {
		return nil, errors.New("not on a fixed local drive")
	}
	// Opened through the drive's root: each folder on the way is opened
	// in turn without following a link out of the drive, so a folder
	// changed into a link meanwhile cannot lead the open anywhere else.
	r, err := os.OpenRoot(path[:3])
	if err != nil {
		return nil, err
	}
	defer r.Close()
	f, err := r.Open(filepath.Clean(path[3:]))
	if err != nil {
		return nil, err
	}
	h := windows.Handle(f.Fd())
	var info windows.ByHandleFileInformation
	if err := windows.GetFileInformationByHandle(h, &info); err != nil {
		f.Close()
		return nil, err
	}
	size := int64(info.FileSizeHigh)<<32 | int64(info.FileSizeLow)
	if info.FileAttributes&(windows.FILE_ATTRIBUTE_DIRECTORY|windows.FILE_ATTRIBUTE_REPARSE_POINT|windows.FILE_ATTRIBUTE_DEVICE) != 0 || size > maxUpdateSize {
		f.Close()
		return nil, errors.New("not a file Linker installs")
	}
	if t, err := windows.GetFileType(h); err != nil || t != windows.FILE_TYPE_DISK {
		f.Close()
		return nil, errors.New("not a file on disk")
	}
	return f, nil
}

// copyLimited copies at most max bytes from in to dst (through dst.tmp);
// more is an error.
func copyLimited(in io.Reader, dst string, max int64) error {
	tmp := dst + ".tmp"
	out, err := os.OpenFile(tmp, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o755)
	if err != nil {
		return err
	}
	n, err := io.Copy(out, io.LimitReader(in, max+1))
	if cerr := out.Close(); err == nil {
		err = cerr
	}
	if err == nil && n > max {
		err = errors.New("the file is too large")
	}
	if err == nil {
		err = os.Rename(tmp, dst)
	}
	if err != nil {
		os.Remove(tmp)
	}
	return err
}

// withoutPath is err without the path an *fs.PathError names: the log
// keeps why a file the caller named could not be used, not its path.
func withoutPath(err error) error {
	var pe *fs.PathError
	if errors.As(err, &pe) {
		return fmt.Errorf("%s: %w", pe.Op, pe.Err)
	}
	return err
}
