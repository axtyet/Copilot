//go:build windows

package wininstall

import "golang.org/x/sys/windows"

// DefaultMachineLayout is this computer's all-users layout, from the
// Windows known folders. An unreadable folder leaves the layout invalid,
// so nothing is installed for all users.
func DefaultMachineLayout() MachineLayout {
	pf, err1 := windows.KnownFolderPath(windows.FOLDERID_ProgramFiles, 0)
	pd, err2 := windows.KnownFolderPath(windows.FOLDERID_ProgramData, 0)
	sm, err3 := windows.KnownFolderPath(windows.FOLDERID_CommonPrograms, 0)
	if err1 != nil || err2 != nil || err3 != nil {
		return MachineLayout{}
	}
	return MachineLayout{ProgramFiles: pf, ProgramData: pd, CommonPrograms: sm, checkRoots: true}
}
