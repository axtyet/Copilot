package helper

import (
	"context"
	"debug/buildinfo"
	"debug/pe"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/chenhg5/linker/internal/tunmark"
	"io"
	"log"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"
	"unsafe"

	"github.com/Microsoft/go-winio"
	"github.com/chenhg5/linker/internal/core/remote"
	"github.com/chenhg5/linker/internal/localpipe"
	"github.com/chenhg5/linker/internal/version"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
)

// Install is intentionally not allowed to turn the separate CLI into a
// service. The Windows payload is the App's single exe, dispatched early.
func Install(string, int) error {
	return errors.New("install the Windows helper using Linker.exe --install-helper in an administrator terminal")
}

func closeLocks(handles []windows.Handle) {
	for i := len(handles) - 1; i >= 0; i-- {
		windows.CloseHandle(handles[i])
	}
}

func lockServiceDirectories(binary, dir string, create bool) ([]windows.Handle, error) {
	programs, data := filepath.Dir(filepath.Dir(binary)), filepath.Dir(filepath.Dir(dir))
	var locks []windows.Handle
	for _, item := range []struct {
		path          string
		private, root bool
	}{
		{programs, false, true}, {data, false, true},
		{filepath.Dir(binary), false, false}, {filepath.Dir(dir), true, false}, {dir, true, false},
	} {
		var h windows.Handle
		var err error
		if create && !item.root {
			h, err = createProtectedDir(item.path, item.private)
		} else {
			h, err = lockObject(item.path, item.private, item.root)
		}
		if err != nil {
			closeLocks(locks)
			return nil, err
		}
		locks = append(locks, h)
	}
	return locks, nil
}

func requireElevated() error {
	if !windows.GetCurrentProcessToken().IsElevated() {
		return errors.New("Windows helper installation requires an elevated administrator account")
	}
	return nil
}

// InstallWindows copies this App into Program Files and registers its fixed
// LocalSystem service. expectedSID must be the account before UAC, or empty
// when explicitly invoked from an already elevated administrator terminal.
func InstallWindows(label, expectedSID string) error {
	if err := requireElevated(); err != nil {
		return err
	}
	name, binary, dir, _, err := localpipe.ServiceLocation(label)
	if err != nil {
		return err
	}
	sid, err := WindowsOwnerSID()
	if err != nil {
		return err
	}
	if expectedSID != "" && expectedSID != sid {
		return errors.New("the elevated account differs from the requested helper owner")
	}
	home, err := windows.GetCurrentProcessToken().GetUserProfileDirectory()
	if err != nil {
		return err
	}
	owner := windowsOwner{Label: label, SID: sid, Home: home, Version: version.Version}
	if err := owner.validate(label); err != nil {
		return err
	}
	src, err := os.Executable()
	if err != nil {
		return err
	}
	if strings.EqualFold(src, binary) {
		return errors.New("install from the downloaded App, not the installed service executable")
	}
	if err := validateAppImage(src); err != nil {
		return err
	}
	// Limit SeRestorePrivilege to this installer thread. It lets newly
	// created objects be owned by Administrators rather than the installer
	// account, which otherwise retains an implicit right to rewrite the DACL.
	return winio.RunWithPrivilege("SeRestorePrivilege", func() (result error) {
		locks, err := lockServiceDirectories(binary, dir, true)
		if err != nil {
			return err
		}
		defer closeLocks(locks)
		defer func() {
			if err := installLog(dir, result); err != nil {
				result = errors.Join(result, err)
			}
		}()
		lock, err := newProtectedFile(filepath.Join(dir, "install.lock"), true)
		if err != nil {
			return fmt.Errorf("helper install is already running, or its lock requires administrator cleanup: %w", err)
		}
		defer os.Remove(lock.Name())
		defer lock.Close()
		if err := otherAccountsTUN(dir, owner.SID); err != nil {
			return err
		}
		return installWindowsLocked(name, binary, dir, src, owner)
	})
}

func installLog(dir string, result error) error {
	path := filepath.Join(dir, "install.log")
	f, err := newProtectedFile(path, true)
	if errors.Is(err, windows.ERROR_FILE_EXISTS) || errors.Is(err, windows.ERROR_ALREADY_EXISTS) {
		h, checkErr := lockProtected(path, true)
		if checkErr != nil {
			return checkErr
		}
		defer windows.CloseHandle(h)
		f, err = os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0)
	}
	if err != nil {
		return err
	}
	defer f.Close()
	l := log.New(f, "linker helper installer: ", log.LstdFlags)
	if result != nil {
		l.Printf("failed: %v", result)
	} else {
		l.Print("ready")
	}
	return nil
}

func installWindowsLocked(name, binary, dir, source string, owner windowsOwner) (result error) {
	m, err := mgr.Connect()
	if err != nil {
		return err
	}
	defer m.Disconnect()
	s, err := m.OpenService(name)
	created := false
	wasRunning := false
	previousVersion := ""
	defer func() {
		if s != nil {
			if result != nil && wasRunning && !created {
				status, err := s.Query()
				if err == nil && status.State == svc.Stopped {
					if err := s.Start(); err != nil {
						result = errors.Join(result, fmt.Errorf("restart previous helper: %w", err))
					} else if err := waitHelperReady(owner.Label, previousVersion); err != nil {
						result = errors.Join(result, fmt.Errorf("previous helper health: %w", err))
					}
				}
			}
			s.Close()
		}
	}()
	if err != nil && !errors.Is(err, windows.ERROR_SERVICE_DOES_NOT_EXIST) {
		return err
	}
	if s != nil {
		if err := localpipe.VerifyService(s, binary, owner.Label); err != nil {
			return err
		}
		status, err := s.Query()
		if err != nil {
			return err
		}
		wasRunning = status.State != svc.Stopped
		if err := stopWindowsService(s); err != nil {
			return err
		}
	}
	// Both versions stay in protected directories. Never replace a running
	// executable; SCM must report STOPPED before staging or rollback.
	oldBinary, oldOwner := binary+".previous", filepath.Join(dir, "owner.json.previous")
	ownerPath := filepath.Join(dir, "owner.json")
	for _, path := range []string{oldBinary, oldOwner, binary + ".new", ownerPath + ".new"} {
		if _, err := os.Lstat(path); err == nil {
			return errors.New("previous helper installation is unfinished; administrator recovery is required")
		} else if !os.IsNotExist(err) {
			return err
		}
	}
	hadBinary, err := backupProtected(binary, oldBinary, false)
	if err != nil {
		return err
	}
	hadOwner, err := backupProtected(ownerPath, oldOwner, true)
	if err != nil {
		if hadBinary {
			err = errors.Join(err, os.Rename(oldBinary, binary))
		}
		return err
	}
	if hadOwner {
		var previous windowsOwner
		if b, err := os.ReadFile(oldOwner); err == nil && json.Unmarshal(b, &previous) == nil {
			previousVersion = previous.Version
		}
	}
	defer func() {
		if result == nil {
			result = errors.Join(removeIfExists(oldBinary), removeIfExists(oldOwner))
			return
		}
		// Preserve rollback files if the new process cannot be stopped.
		if s != nil {
			if err := stopWindowsService(s); err != nil {
				result = errors.Join(result, fmt.Errorf("rollback stop: %w", err))
				return
			}
		}
		for _, path := range []string{binary, ownerPath, binary + ".new", ownerPath + ".new"} {
			result = errors.Join(result, removeIfExists(path))
		}
		if hadBinary {
			result = errors.Join(result, os.Rename(oldBinary, binary))
		}
		if hadOwner {
			result = errors.Join(result, os.Rename(oldOwner, ownerPath))
		}
		if created && s != nil {
			result = errors.Join(result, s.Delete())
		}
	}()
	if err := copyApp(source, binary+".new"); err != nil {
		return err
	}
	if err := validateAppImage(binary + ".new"); err != nil {
		return err
	}
	b, err := json.Marshal(owner)
	if err != nil {
		return err
	}
	f, err := newProtectedFile(ownerPath+".new", true)
	if err != nil {
		return err
	}
	_, writeErr := f.Write(b)
	err = errors.Join(writeErr, f.Sync(), f.Close())
	if err != nil {
		return err
	}
	if err := os.Rename(binary+".new", binary); err != nil {
		return err
	}
	if err := os.Rename(ownerPath+".new", ownerPath); err != nil {
		return err
	}
	if s == nil {
		s, err = m.CreateService(name, binary, mgr.Config{DisplayName: name,
			Description: "Linker enhanced-mode helper", StartType: mgr.StartAutomatic,
			ServiceType: windows.SERVICE_WIN32_OWN_PROCESS, ServiceStartName: "LocalSystem"},
			"--helper-run", "--label", owner.Label)
		if err != nil {
			return err
		}
		created = true
	}
	if err := localpipe.ProtectService(s); err != nil {
		return err
	}
	if err := localpipe.VerifyService(s, binary, owner.Label); err != nil {
		return err
	}
	if err := s.SetRecoveryActions([]mgr.RecoveryAction{{Type: mgr.ServiceRestart, Delay: 5 * time.Second},
		{Type: mgr.ServiceRestart, Delay: 5 * time.Second}, {Type: mgr.ServiceRestart, Delay: 5 * time.Second}}, 86400); err != nil {
		return err
	}
	if err := s.SetRecoveryActionsOnNonCrashFailures(true); err != nil {
		return err
	}
	if err := s.Start(); err != nil {
		return err
	}
	if err := waitHelperReady(owner.Label, version.Version); err != nil {
		return fmt.Errorf("Windows helper health check failed; restoring previous installation: %w", err)
	}
	return nil
}

func waitHelperReady(label, wantVersion string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	client := remote.Dial(PathsFor(label).Socket)
	for {
		probe, done := context.WithTimeout(ctx, time.Second)
		got, err := client.LinkerVersionContext(probe)
		done()
		if err == nil && got != "" && (wantVersion == "" || got == wantVersion) {
			return nil
		}
		select {
		case <-ctx.Done():
			return errors.New("helper did not answer with the expected version before the deadline")
		case <-time.After(100 * time.Millisecond):
		}
	}
}

func backupProtected(source, backup string, private bool) (bool, error) {
	h, err := lockProtected(source, private)
	if errors.Is(err, windows.ERROR_FILE_NOT_FOUND) || errors.Is(err, windows.ERROR_PATH_NOT_FOUND) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	windows.CloseHandle(h)
	return true, os.Rename(source, backup)
}

func removeIfExists(path string) error {
	err := os.Remove(path)
	if os.IsNotExist(err) {
		return nil
	}
	return err
}

func copyApp(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := newProtectedFile(dst, false)
	if err != nil {
		return err
	}
	_, copyErr := io.Copy(out, in)
	return errors.Join(copyErr, out.Sync(), out.Close())
}

type windowsServiceControl interface {
	Query() (svc.Status, error)
	Control(svc.Cmd) (svc.Status, error)
}

func stopWindowsService(s windowsServiceControl) error {
	// A Go service can report STOPPED just before its process exits. Keep a
	// handle to the running own-process service and wait for its image lock.
	var process windows.Handle
	if native, ok := s.(*mgr.Service); ok {
		var status windows.SERVICE_STATUS_PROCESS
		var needed uint32
		if err := windows.QueryServiceStatusEx(native.Handle, windows.SC_STATUS_PROCESS_INFO,
			(*byte)(unsafe.Pointer(&status)), uint32(unsafe.Sizeof(status)), &needed); err != nil {
			return err
		}
		if status.CurrentState == windows.SERVICE_RUNNING && status.ProcessId != 0 {
			var err error
			process, err = windows.OpenProcess(windows.SYNCHRONIZE, false, status.ProcessId)
			if err != nil {
				return err
			}
			defer windows.CloseHandle(process)
		}
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	if err := stopServiceContext(ctx, s); err != nil {
		return err
	}
	if process != 0 {
		state, err := windows.WaitForSingleObject(process, 5000)
		if err != nil {
			return err
		}
		if state != windows.WAIT_OBJECT_0 {
			return errors.New("Windows helper process is still exiting; executable has not been replaced")
		}
	}
	return nil
}

func stopServiceContext(ctx context.Context, s windowsServiceControl) error {
	stopSent := false
	for {
		status, err := s.Query()
		if err != nil {
			return err
		}
		if status.State == svc.Stopped {
			return nil
		}
		// START_PENDING services cannot accept STOP. Wait until SCM reports
		// RUNNING or STOPPED, within the same bounded rollback deadline.
		if !stopSent && status.State != svc.StartPending && status.State != svc.StopPending {
			if _, err := s.Control(svc.Stop); err != nil && !errors.Is(err, windows.ERROR_SERVICE_NOT_ACTIVE) {
				return err
			}
			stopSent = true
			continue
		}
		select {
		case <-ctx.Done():
			return errors.New("Windows helper did not stop; executable has not been replaced")
		case <-time.After(100 * time.Millisecond):
		}
	}
}

func Installed(label string) bool {
	name, binary, _, _, err := localpipe.ServiceLocation(label)
	if err != nil {
		return false
	}
	s, err := localpipe.OpenService(name, windows.SERVICE_QUERY_CONFIG|windows.READ_CONTROL)
	if err != nil {
		return false
	}
	defer s.Close()
	return localpipe.VerifyService(s, binary, label) == nil
}

// Uninstall never follows a junction or removes the shared Linker parent,
// so stable/preview installations and the user's normal profile are separate.
func Uninstall(label string) error {
	if err := requireElevated(); err != nil {
		return err
	}
	return winio.RunWithPrivilege("SeRestorePrivilege", func() error { return uninstallWindows(label) })
}

func uninstallWindows(label string) error {
	name, binary, dir, _, err := localpipe.ServiceLocation(label)
	if err != nil {
		return err
	}
	locks, err := lockServiceDirectories(binary, dir, false)
	if err != nil {
		return err
	}
	defer func() { closeLocks(locks) }()
	lock, err := newProtectedFile(filepath.Join(dir, "install.lock"), true)
	if err != nil {
		return err
	}
	defer os.Remove(lock.Name())
	defer lock.Close()
	s, err := localpipe.OpenService(name, windows.SERVICE_QUERY_CONFIG|windows.SERVICE_QUERY_STATUS|windows.SERVICE_STOP|windows.DELETE|windows.READ_CONTROL)
	if err == nil {
		defer s.Close()
		if err := localpipe.VerifyService(s, binary, label); err != nil {
			return err
		}
		if err := stopWindowsService(s); err != nil {
			return err
		}
		if err := s.Delete(); err != nil {
			return err
		}
	} else if !errors.Is(err, windows.ERROR_SERVICE_DOES_NOT_EXIST) {
		return err
	}
	if err := removeIfExists(binary); err != nil {
		return err
	}
	lock.Close()
	if err := removeIfExists(lock.Name()); err != nil {
		return err
	}
	// Release just the private leaf before removing it. Its protected parent
	// stays locked; RemoveAll unlinks reparse points rather than traversing them.
	windows.CloseHandle(locks[len(locks)-1])
	locks = locks[:len(locks)-1]
	return os.RemoveAll(dir)
}

// This is a format/version consistency check, not publisher authentication.
// Code signing remains a separate release requirement (see windows-build.md).
func validateAppImage(path string) error {
	b, err := buildinfo.ReadFile(path)
	if err != nil || b.Path != "github.com/chenhg5/linker/cmd/linker-app" {
		return errors.New("Windows service payload must be the Linker App executable")
	}
	f, err := pe.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	optional, ok := f.OptionalHeader.(*pe.OptionalHeader64)
	if !ok || optional.Subsystem != pe.IMAGE_SUBSYSTEM_WINDOWS_GUI {
		return errors.New("Windows helper payload must be a GUI executable")
	}
	var zero windows.Handle
	n, err := windows.GetFileVersionInfoSize(path, &zero)
	if err != nil || n == 0 {
		return errors.New("Windows helper payload is missing version resources")
	}
	buf := make([]byte, n)
	if err := windows.GetFileVersionInfo(path, 0, n, unsafe.Pointer(&buf[0])); err != nil {
		return err
	}
	var translations *uint16
	var length uint32
	if err := windows.VerQueryValue(unsafe.Pointer(&buf[0]), `\VarFileInfo\Translation`, unsafe.Pointer(&translations), &length); err != nil || length < 4 {
		return errors.New("Windows helper payload has no version translation")
	}
	pair := unsafe.Slice(translations, 2)
	var value *uint16
	key := fmt.Sprintf(`\StringFileInfo\%04x%04x\ProductVersion`, pair[0], pair[1])
	if err := windows.VerQueryValue(unsafe.Pointer(&buf[0]), key, unsafe.Pointer(&value), &length); err != nil {
		return err
	}
	if windows.UTF16PtrToString(value) != version.Version {
		return errors.New("Windows helper payload version differs from this App")
	}
	runtime.KeepAlive(buf)
	return nil
}

// otherAccountsTUN refuses to replace the Helper of another account
// (owner.json in dir) while enhanced mode runs on the computer: replacing
// it could stop that account's connection. The Helper serves one account,
// the one that installed it. The mark does not say whose it is, so the
// refusal blames no one.
func otherAccountsTUN(dir, sid string) error {
	b, err := os.ReadFile(filepath.Join(dir, "owner.json"))
	if err != nil {
		return nil
	}
	var prev windowsOwner
	if json.Unmarshal(b, &prev) != nil || prev.SID == "" || strings.EqualFold(prev.SID, sid) {
		return nil
	}
	if tunmark.InUse() {
		return errors.New("enhanced mode is on on this computer: turn it off first, then install the Linker Helper again")
	}
	return nil
}
