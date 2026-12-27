//go:build windows

package wininstall

import (
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"unsafe"

	"github.com/Microsoft/go-winio"
	"golang.org/x/sys/windows"
)

// asInstaller runs f as the elevated install does: as an administrator,
// with SeRestorePrivilege, so new folders are owned by Administrators.
// Tests that need it skip when not elevated (GitHub's Windows runners
// are).
func asInstaller(t *testing.T, f func() error) error {
	t.Helper()
	if !windows.GetCurrentProcessToken().IsElevated() {
		t.Skip("needs an elevated (administrator) test run")
	}
	return winio.RunWithPrivilege("SeRestorePrivilege", f)
}

// testMachineRoots is testMachine with its Program Files and ProgramData
// in place, as they always are on Windows.
func testMachineRoots(t *testing.T) MachineLayout {
	t.Helper()
	m := testMachine(t.TempDir())
	for _, d := range []string{m.ProgramFiles, m.ProgramData} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	return m
}

// makeDir creates path, whose parent exists, with the permissions of
// sddl, as someone else (or an earlier, careless install) might have.
func makeDir(t *testing.T, path, sddl string) {
	t.Helper()
	sd, err := windows.SecurityDescriptorFromString(sddl)
	if err != nil {
		t.Fatal(err)
	}
	sa := &windows.SecurityAttributes{Length: uint32(unsafe.Sizeof(windows.SecurityAttributes{})), SecurityDescriptor: sd}
	p, _ := windows.UTF16PtrFromString(path)
	err = windows.CreateDirectory(p, sa)
	runtime.KeepAlive(sa)
	if err != nil {
		t.Fatal(err)
	}
}

// TestMachineFoldersAdminOnly: the all-users install creates its folders
// with explicit, admin-only permissions, and finds them acceptable when
// it runs again.
func TestMachineFoldersAdminOnly(t *testing.T) {
	m := testMachineRoots(t)
	err := asInstaller(t, func() error {
		for i := 0; i < 2; i++ {
			locks, err := machineFolders(m)
			if err != nil {
				return err
			}
			locks.close()
		}
		return nil
	})
	if err != nil {
		t.Fatalf("machineFolders: %v", err)
	}
	for _, d := range []struct {
		path      string
		adminOnly bool
	}{{m.InstallDir(), false}, {m.DataRoot(), true}, {m.StateDir(), false}} {
		sd, err := windows.GetNamedSecurityInfo(d.path, windows.SE_FILE_OBJECT, windows.OWNER_SECURITY_INFORMATION|windows.DACL_SECURITY_INFORMATION)
		if err != nil {
			t.Fatal(err)
		}
		if owner, _, _ := sd.Owner(); owner == nil || owner.String() != "S-1-5-32-544" {
			t.Errorf("%s: owner %v, want Administrators", d.path, owner)
		}
		ctl, _, _ := sd.Control()
		if ctl&windows.SE_DACL_PROTECTED == 0 {
			t.Errorf("%s: its permissions are inherited", d.path)
		}
		if err := checkDescriptor(sd, d.adminOnly, false); err != nil {
			t.Errorf("%s: %v", d.path, err)
		}
	}
}

// TestMachineFoldersRefuseOthers: a folder the install needs that already
// exists and that users can change, or that has another owner, stops the
// install. It is neither used nor taken over, and it is left as it was.
func TestMachineFoldersRefuseOthers(t *testing.T) {
	for _, tc := range []struct {
		name string
		// make sets up the folder; it returns the folder the install must
		// refuse.
		make func(t *testing.T, m MachineLayout) string
	}{
		{"users can change it", func(t *testing.T, m MachineLayout) string {
			// Its parent is Linker's own; the folder is owned by
			// Administrators, but Users have full control of it.
			h, err := protectedDir(m.DataRoot(), true)
			if err != nil {
				t.Fatal(err)
			}
			windows.CloseHandle(h)
			makeDir(t, m.StateDir(), "O:BAG:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FA;;;BU)")
			return m.StateDir()
		}},
		{"users can read the admin-only folder", func(t *testing.T, m MachineLayout) string {
			makeDir(t, m.DataRoot(), sharedSDDL)
			return m.DataRoot()
		}},
		{"made without Linker's permissions", func(t *testing.T, m MachineLayout) string {
			// A plain folder: its creator owns it and may change it.
			if err := os.Mkdir(m.InstallDir(), 0o755); err != nil {
				t.Fatal(err)
			}
			return m.InstallDir()
		}},
		{"a link", func(t *testing.T, m MachineLayout) string {
			target := filepath.Join(filepath.Dir(m.ProgramFiles), "elsewhere")
			makeDir(t, target, sharedSDDL)
			if err := os.Symlink(target, m.InstallDir()); err != nil {
				t.Skipf("cannot make a link here: %v", err)
			}
			return m.InstallDir()
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			m := testMachineRoots(t)
			var bad string
			err := asInstaller(t, func() error {
				bad = tc.make(t, m)
				locks, err := machineFolders(m)
				if err == nil {
					locks.close()
				}
				return err
			})
			if !errors.Is(err, errUnsafeFolder) || !strings.Contains(err.Error(), bad) {
				t.Fatalf("machineFolders: %v, want %s refused", err, bad)
			}
		})
	}
}

// TestElevatedOnCI: CI's Windows runner runs as administrator, which the
// all-users tests need (asInstaller skips them otherwise). There, a run
// that is not elevated fails instead of skipping them unnoticed.
func TestElevatedOnCI(t *testing.T) {
	if os.Getenv("CI") != "true" {
		t.Skip("not on CI")
	}
	if !windows.GetCurrentProcessToken().IsElevated() {
		t.Fatal("CI runs the Windows tests without administrator rights: the all-users tests would be skipped")
	}
}
