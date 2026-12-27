//go:build windows

package wininstall

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"unsafe"

	"golang.org/x/sys/windows"
)

// The all-users folders are created with these permissions, explicit and
// not inherited (P), the same as the Linker Helper's
// (internal/helper/security_windows.go), so either can be installed
// first. adminOnlySDDL is for %ProgramData%\Linker, which the Helper keeps
// to administrators; sharedSDDL adds read and run for Users.
const (
	adminOnlySDDL = "O:BAG:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)"
	sharedSDDL    = adminOnlySDDL + "(A;OICI;0x1200a9;;;BU)"

	fileDeleteChild = 0x00000040
)

// errUnsafeFolder: a folder the all-users install needs exists, and
// Linker did not create it (another owner, or others may change it). The
// install stops instead of using it or taking it over.
var errUnsafeFolder = errors.New("unsafe folder")

// folderLocks are folders held open while the install works in them: no
// sharing of delete, so none can be renamed or replaced meanwhile.
type folderLocks []windows.Handle

func (f folderLocks) close() {
	for i := len(f) - 1; i >= 0; i-- {
		windows.CloseHandle(f[i])
	}
}

// machineFolders creates (or checks) the all-users folders and holds them
// open: Program Files and ProgramData themselves (only checked, when the
// layout says so), C:\Program Files\Linker, %ProgramData%\Linker (admin
// only) and %ProgramData%\Linker\App. Callers run with
// SeRestorePrivilege, so a new folder's owner is Administrators.
func machineFolders(m MachineLayout) (folderLocks, error) {
	var locks folderLocks
	if m.checkRoots {
		for _, root := range []string{m.ProgramFiles, m.ProgramData} {
			h, err := openChecked(root, false, true)
			if err != nil {
				locks.close()
				return nil, err
			}
			locks = append(locks, h)
		}
	}
	for _, d := range []struct {
		path      string
		adminOnly bool
	}{
		{m.InstallDir(), false},
		{m.DataRoot(), true},
		{m.StateDir(), false},
	} {
		h, err := protectedDir(d.path, d.adminOnly)
		if err != nil {
			locks.close()
			return nil, err
		}
		locks = append(locks, h)
	}
	return locks, nil
}

// existingMachineFolders checks the all-users folders that are there, as
// machineFolders does, before an uninstall removes anything in them; it
// creates none. It holds open the parents (the roots, InstallDir and
// DataRoot), which the uninstall removes only once it has closed them;
// StateDir, which it removes, is checked and closed again.
func existingMachineFolders(m MachineLayout) (folderLocks, error) {
	var locks folderLocks
	if m.checkRoots {
		for _, root := range []string{m.ProgramFiles, m.ProgramData} {
			h, err := openChecked(root, false, true)
			if err != nil {
				locks.close()
				return nil, err
			}
			locks = append(locks, h)
		}
	}
	for _, d := range []struct {
		path            string
		adminOnly, hold bool
	}{
		{m.InstallDir(), false, true},
		{m.DataRoot(), true, true},
		{m.StateDir(), false, false},
	} {
		if _, err := os.Lstat(d.path); os.IsNotExist(err) {
			continue
		}
		h, err := openChecked(d.path, d.adminOnly, false)
		if err != nil {
			locks.close()
			return nil, err
		}
		if d.hold {
			locks = append(locks, h)
		} else {
			windows.CloseHandle(h)
		}
	}
	return locks, nil
}

// protectedDir creates path with the admin-only permissions (adminOnly:
// administrators alone; else Users may also read and run), or, when it is
// already there, checks that it is one: owned by SYSTEM, Administrators or
// TrustedInstaller, not a link, and changeable by nobody else. It returns
// the folder held open.
func protectedDir(path string, adminOnly bool) (windows.Handle, error) {
	sddl := sharedSDDL
	if adminOnly {
		sddl = adminOnlySDDL
	}
	sd, err := windows.SecurityDescriptorFromString(sddl)
	if err != nil {
		return 0, err
	}
	sa := &windows.SecurityAttributes{Length: uint32(unsafe.Sizeof(windows.SecurityAttributes{})), SecurityDescriptor: sd}
	p, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return 0, err
	}
	err = windows.CreateDirectory(p, sa)
	runtime.KeepAlive(sa)
	if err != nil && !errors.Is(err, windows.ERROR_ALREADY_EXISTS) {
		return 0, fmt.Errorf("create %s: %w", path, err)
	}
	return openChecked(path, adminOnly, false)
}

// openChecked opens an existing folder without following a link, checks
// it as protectedDir says (root: Program Files or ProgramData themselves,
// where everyone may create folders but not change or remove theirs), and
// holds it open.
func openChecked(path string, adminOnly, root bool) (windows.Handle, error) {
	p, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return 0, err
	}
	h, err := windows.CreateFile(p, windows.READ_CONTROL|windows.FILE_READ_ATTRIBUTES,
		windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE, nil, windows.OPEN_EXISTING,
		windows.FILE_FLAG_OPEN_REPARSE_POINT|windows.FILE_FLAG_BACKUP_SEMANTICS, 0)
	if err != nil {
		return 0, fmt.Errorf("open %s: %w", path, err)
	}
	if err := checkOpened(h, p, adminOnly, root); err != nil {
		windows.CloseHandle(h)
		return 0, fmt.Errorf("%w: %s: %v", errUnsafeFolder, path, err)
	}
	return h, nil
}

func checkOpened(h windows.Handle, p *uint16, adminOnly, root bool) error {
	var info windows.ByHandleFileInformation
	if err := windows.GetFileInformationByHandle(h, &info); err != nil {
		return err
	}
	if info.FileAttributes&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0 {
		return errors.New("it is a link")
	}
	if info.FileAttributes&windows.FILE_ATTRIBUTE_DIRECTORY == 0 {
		return errors.New("it is not a folder")
	}
	if err := checkFinalPath(h, p); err != nil {
		return err
	}
	sd, err := windows.GetSecurityInfo(h, windows.SE_FILE_OBJECT, windows.OWNER_SECURITY_INFORMATION|windows.DACL_SECURITY_INFORMATION)
	if err != nil {
		return err
	}
	return checkDescriptor(sd, adminOnly, root)
}

// checkFinalPath: the folder opened is the one named, not reached through
// a link further up.
func checkFinalPath(h windows.Handle, expected *uint16) error {
	final, long := make([]uint16, 32768), make([]uint16, 32768)
	n, err := windows.GetFinalPathNameByHandle(h, &final[0], uint32(len(final)), 0)
	if err != nil {
		return err
	}
	if n == 0 || n >= uint32(len(final)) {
		return errors.New("its path cannot be read")
	}
	m, err := windows.GetLongPathName(expected, &long[0], uint32(len(long)))
	if err != nil {
		return err
	}
	if m == 0 || m >= uint32(len(long)) {
		return errors.New("its path cannot be read")
	}
	actual := strings.TrimPrefix(windows.UTF16ToString(final[:n]), `\\?\`)
	if !strings.EqualFold(actual, windows.UTF16ToString(long[:m])) {
		return errors.New("it leads somewhere else")
	}
	return nil
}

// checkDescriptor: the owner is trusted, and no one else may change the
// folder (adminOnly: no one else has any access). In root folders others
// may create their own folders, which is how Windows sets up ProgramData.
func checkDescriptor(sd *windows.SECURITY_DESCRIPTOR, adminOnly, root bool) error {
	owner, _, err := sd.Owner()
	if err != nil || owner == nil || !trustedSID(owner.String()) {
		return errors.New("its owner is not SYSTEM, Administrators or TrustedInstaller")
	}
	dacl, _, err := sd.DACL()
	if err != nil || dacl == nil {
		return errors.New("it has no access list")
	}
	write := windows.ACCESS_MASK(windows.GENERIC_ALL | windows.GENERIC_WRITE | windows.WRITE_DAC | windows.WRITE_OWNER | windows.DELETE |
		windows.FILE_WRITE_DATA | windows.FILE_APPEND_DATA | windows.FILE_WRITE_EA | windows.FILE_WRITE_ATTRIBUTES | fileDeleteChild)
	if root {
		write &^= windows.FILE_WRITE_DATA | windows.FILE_APPEND_DATA | windows.FILE_WRITE_EA | windows.FILE_WRITE_ATTRIBUTES
	}
	for i := uint32(0); i < uint32(dacl.AceCount); i++ {
		var ace *windows.ACCESS_ALLOWED_ACE
		if err := windows.GetAce(dacl, i, &ace); err != nil {
			return err
		}
		if ace.Header.AceFlags&windows.INHERIT_ONLY_ACE != 0 || ace.Header.AceType == windows.ACCESS_DENIED_ACE_TYPE {
			continue
		}
		if ace.Header.AceType != windows.ACCESS_ALLOWED_ACE_TYPE {
			return errors.New("it has an access entry of an unexpected kind")
		}
		sid := (*windows.SID)(unsafe.Pointer(&ace.SidStart)).String()
		if trustedSID(sid) {
			continue
		}
		if adminOnly || ace.Mask&write != 0 {
			return fmt.Errorf("%s may change it", sid)
		}
	}
	return nil
}

// trustedSID: SYSTEM, Administrators, TrustedInstaller.
func trustedSID(s string) bool {
	return s == "S-1-5-18" || s == "S-1-5-32-544" ||
		s == "S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464"
}

// secureTree gives the folder path, and the files directly in it, the
// permissions protectedDir creates: owned by Administrators, with only
// the listed access. Under SeRestorePrivilege. For a folder made by code
// that creates it plainly (update.ReplaceExe's kept copy), which leaves
// the account that ran it as the owner.
func secureTree(path string, adminOnly bool) error {
	sddl := sharedSDDL
	if adminOnly {
		sddl = adminOnlySDDL
	}
	sd, err := windows.SecurityDescriptorFromString(sddl)
	if err != nil {
		return err
	}
	owner, _, err := sd.Owner()
	if err != nil {
		return err
	}
	dacl, _, err := sd.DACL()
	if err != nil {
		return err
	}
	set := func(p string) error {
		return windows.SetNamedSecurityInfo(p, windows.SE_FILE_OBJECT,
			windows.OWNER_SECURITY_INFORMATION|windows.DACL_SECURITY_INFORMATION|windows.PROTECTED_DACL_SECURITY_INFORMATION,
			owner, nil, dacl, nil)
	}
	if err := set(path); err != nil {
		return fmt.Errorf("%s: %w", path, err)
	}
	entries, err := os.ReadDir(path)
	if err != nil {
		return err
	}
	for _, e := range entries {
		if err := set(filepath.Join(path, e.Name())); err != nil {
			return fmt.Errorf("%s: %w", e.Name(), err)
		}
	}
	return nil
}
