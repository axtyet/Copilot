package localpipe

import (
	"context"
	"errors"
	"fmt"
	"net"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc/mgr"
)

// ServiceLocation deliberately accepts only the two shipped helper identities.
// Known folders come from Windows, not an elevated process's environment.
func ServiceName(label string) (string, error) {
	switch label {
	case "dev.linker.helper":
		return "LinkerHelper", nil
	case "dev.linker.helper.preview":
		return "LinkerHelperPreview", nil
	default:
		return "", errors.New("unknown Windows helper label")
	}
}

func ServiceLocation(label string) (name, binary, dir, pipe string, err error) {
	name, err = ServiceName(label)
	if err != nil {
		return "", "", "", "", err
	}
	leaf := "Helper"
	if label == "dev.linker.helper.preview" {
		leaf = "HelperPreview"
	}
	programs, err := windows.KnownFolderPath(windows.FOLDERID_ProgramFiles, 0)
	if err != nil {
		return "", "", "", "", err
	}
	data, err := windows.KnownFolderPath(windows.FOLDERID_ProgramData, 0)
	if err != nil {
		return "", "", "", "", err
	}
	return name, filepath.Join(programs, "Linker", name+".exe"), filepath.Join(data, "Linker", leaf), pipePrefix + "linker-helper-" + label, nil
}

// OpenService uses only the requested SCM rights. mgr.Connect/OpenService
// request ALL_ACCESS and cannot be used for status by a normal UAC token.
func OpenService(name string, access uint32) (*mgr.Service, error) {
	h, err := windows.OpenSCManager(nil, nil, windows.SC_MANAGER_CONNECT)
	if err != nil {
		return nil, err
	}
	defer windows.CloseServiceHandle(h)
	n, err := windows.UTF16PtrFromString(name)
	if err != nil {
		return nil, err
	}
	s, err := windows.OpenService(h, n, access)
	if err != nil {
		return nil, err
	}
	return &mgr.Service{Name: name, Handle: s}, nil
}

func validServiceConfig(c mgr.Config, binary, label string) bool {
	argv, err := windows.DecomposeCommandLine(c.BinaryPathName)
	return err == nil && len(argv) == 4 && strings.EqualFold(argv[0], binary) &&
		slices.Equal(argv[1:], []string{"--helper-run", "--label", label}) &&
		c.ServiceType == windows.SERVICE_WIN32_OWN_PROCESS &&
		(strings.EqualFold(c.ServiceStartName, "LocalSystem") || strings.EqualFold(c.ServiceStartName, `NT AUTHORITY\LocalSystem`))
}

// VerifyService rejects a service which could execute a different binary or
// run as a user. The SCM database is the authority, not pipe-supplied metadata.
func VerifyService(s *mgr.Service, binary, label string) error {
	c, err := s.Config()
	if err != nil {
		return err
	}
	if !validServiceConfig(c, binary, label) {
		return errors.New("Windows helper service configuration does not match Linker")
	}
	sd, err := windows.GetSecurityInfo(s.Handle, windows.SE_SERVICE, windows.OWNER_SECURITY_INFORMATION|windows.DACL_SECURITY_INFORMATION)
	if err != nil {
		return err
	}
	return checkServiceDescriptor(sd)
}

const ServiceSDDL = "O:BAG:BAD:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;0x20005;;;BU)"

// ProtectService prevents the installer's normal token from retaining
// owner/WRITE_DAC privileges on the service object itself.
func ProtectService(s *mgr.Service) error {
	sd, err := windows.SecurityDescriptorFromString(ServiceSDDL)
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
	return windows.SetSecurityInfo(s.Handle, windows.SE_SERVICE,
		windows.OWNER_SECURITY_INFORMATION|windows.DACL_SECURITY_INFORMATION|windows.PROTECTED_DACL_SECURITY_INFORMATION,
		owner, nil, dacl, nil)
}

func checkServiceDescriptor(sd *windows.SECURITY_DESCRIPTOR) error {
	owner, _, err := sd.Owner()
	if err != nil || owner == nil || (owner.String() != systemSID && owner.String() != "S-1-5-32-544") {
		return errors.New("untrusted Windows helper service owner")
	}
	dacl, _, err := sd.DACL()
	if err != nil || dacl == nil {
		return errors.New("missing Windows helper service DACL")
	}
	const write = windows.GENERIC_ALL | windows.GENERIC_WRITE | windows.GENERIC_EXECUTE | windows.WRITE_DAC | windows.WRITE_OWNER | windows.DELETE |
		windows.SERVICE_CHANGE_CONFIG | windows.SERVICE_START | windows.SERVICE_STOP | windows.SERVICE_PAUSE_CONTINUE | windows.SERVICE_USER_DEFINED_CONTROL
	for i := uint32(0); i < uint32(dacl.AceCount); i++ {
		var ace *windows.ACCESS_ALLOWED_ACE
		if err := windows.GetAce(dacl, i, &ace); err != nil {
			return err
		}
		if ace.Header.AceFlags&windows.INHERIT_ONLY_ACE != 0 {
			continue
		}
		if ace.Header.AceType == windows.ACCESS_DENIED_ACE_TYPE {
			continue
		}
		if ace.Header.AceType != windows.ACCESS_ALLOWED_ACE_TYPE {
			return errors.New("unsupported helper service ACE")
		}
		sid := (*windows.SID)(unsafe.Pointer(&ace.SidStart)).String()
		if sid != systemSID && sid != "S-1-5-32-544" && ace.Mask&write != 0 {
			return errors.New("Windows helper service is modifiable without elevation")
		}
	}
	return nil
}

// DialService binds each connection to the SCM-reported LocalSystem service
// process before HTTP sends any bytes. An unprivileged process squatting on
// the pipe cannot capture configs. No extra token/process rights are granted
// to the owner just to query the SYSTEM token.
func DialService(ctx context.Context, label string) (net.Conn, error) {
	name, binary, _, endpoint, err := ServiceLocation(label)
	if err != nil {
		return nil, err
	}
	s, err := OpenService(name, windows.SERVICE_QUERY_CONFIG|windows.SERVICE_QUERY_STATUS|windows.READ_CONTROL)
	if err != nil {
		return nil, fmt.Errorf("query Windows helper service: %w", err)
	}
	defer s.Close()
	if err := VerifyService(s, binary, label); err != nil {
		return nil, err
	}
	c, err := DialContext(ctx, endpoint)
	if err != nil {
		return nil, err
	}
	if err = matchServiceProcess(c, s, binary); err != nil {
		c.Close()
		return nil, err
	}
	return c, nil
}

func matchServiceProcess(c net.Conn, s *mgr.Service, binary string) error {
	f, ok := c.(interface{ Fd() uintptr })
	if !ok {
		return errors.New("helper pipe has no server handle")
	}
	defer runtime.KeepAlive(c)
	var pid uint32
	if err := windows.GetNamedPipeServerProcessId(windows.Handle(f.Fd()), &pid); err != nil {
		return err
	}
	// Hold the process object across the SCM query to prevent PID reuse.
	// Querying its image requires no VM or token-duplication permission.
	process, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(process)
	image := make([]uint16, 32768)
	n := uint32(len(image))
	if err := windows.QueryFullProcessImageName(process, 0, &image[0], &n); err != nil {
		return err
	}
	if !strings.EqualFold(windows.UTF16ToString(image[:n]), binary) {
		return errors.New("helper pipe server image differs from the protected service executable")
	}
	var status windows.SERVICE_STATUS_PROCESS
	var needed uint32
	if err := windows.QueryServiceStatusEx(s.Handle, windows.SC_STATUS_PROCESS_INFO, (*byte)(unsafe.Pointer(&status)), uint32(unsafe.Sizeof(status)), &needed); err != nil {
		return err
	}
	// Microsoft's API only guarantees a valid PID after SERVICE_RUNNING.
	if pid == 0 || status.ProcessId != pid || status.CurrentState != windows.SERVICE_RUNNING {
		return errors.New("helper pipe server is not the registered LocalSystem service process")
	}
	return nil
}
