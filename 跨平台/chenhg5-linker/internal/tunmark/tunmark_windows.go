package tunmark

import (
	"errors"
	"fmt"
	"log"
	"sync"
	"unsafe"

	"golang.org/x/sys/windows"

	"github.com/chenhg5/linker/internal/core"
)

// The mark is a mutex in a private namespace whose boundary requires the
// Administrators group: only a token with Administrators enabled (an
// elevated Linker, the Linker Helper as SYSTEM) can create or open the
// namespace, so the mark can only be made by Linker's elevated parts. An
// object of the same name anywhere else is not the mark and changes
// nothing.
const (
	boundary = "LinkerEnhancedMode"
	prefix   = "Linker"
	leaf     = "EnhancedMode"
)

// sddl gives SYSTEM and Administrators access to the namespace and the
// mark, and no one else.
const sddl = "D:P(A;;GA;;;SY)(A;;GA;;;BA)"

var (
	kernel32                       = windows.NewLazySystemDLL("kernel32.dll")
	procCreateBoundaryDescriptorW  = kernel32.NewProc("CreateBoundaryDescriptorW")
	procAddSIDToBoundaryDescriptor = kernel32.NewProc("AddSIDToBoundaryDescriptor")
	procDeleteBoundaryDescriptor   = kernel32.NewProc("DeleteBoundaryDescriptor")
	procCreatePrivateNamespaceW    = kernel32.NewProc("CreatePrivateNamespaceW")
	procOpenPrivateNamespaceW      = kernel32.NewProc("OpenPrivateNamespaceW")
	procClosePrivateNamespace      = kernel32.NewProc("ClosePrivateNamespace")
)

// held counts this process's TUN cores: the mark is made for the first
// and dropped after the last, so a process restarting its own core
// (a reload, the Helper's restore) never refuses itself.
var held struct {
	mu sync.Mutex
	n  int
	ns windows.Handle // the private namespace, kept open with the mark
	h  windows.Handle // the mark; 0 when it could not be made (fail open)
}

// Hold marks that this process runs enhanced mode, until release. It
// fails with core.ErrTUNOtherAccount only when another process holds the
// mark. When the mark cannot be made for another reason (no namespace,
// not elevated), it goes on without one, as before there was a mark.
func Hold() (release func(), err error) {
	return hold(prefix)
}

func hold(pfx string) (func(), error) {
	held.mu.Lock()
	defer held.mu.Unlock()
	if held.n == 0 {
		ns, err := namespace(pfx, true)
		if err != nil {
			log.Printf("tunmark: enhanced mode runs without the computer-wide mark: %v", err)
		} else {
			h, err := create(pfx)
			if err != nil {
				closeNamespace(ns)
				if errors.Is(err, core.ErrTUNOtherAccount) {
					return nil, err
				}
				log.Printf("tunmark: enhanced mode runs without the computer-wide mark: %v", err)
			} else {
				held.ns, held.h = ns, h
			}
		}
	}
	held.n++
	var once sync.Once
	return func() {
		once.Do(func() {
			held.mu.Lock()
			defer held.mu.Unlock()
			if held.n--; held.n == 0 && held.h != 0 {
				windows.CloseHandle(held.h)
				closeNamespace(held.ns)
				held.ns, held.h = 0, 0
			}
		})
	}, nil
}

// marked reports whether this process really holds the mark (tests).
func marked() bool {
	held.mu.Lock()
	defer held.mu.Unlock()
	return held.h != 0
}

func securityAttributes() (*windows.SecurityAttributes, error) {
	sd, err := windows.SecurityDescriptorFromString(sddl)
	if err != nil {
		return nil, err
	}
	return &windows.SecurityAttributes{Length: uint32(unsafe.Sizeof(windows.SecurityAttributes{})), SecurityDescriptor: sd}, nil
}

// namespace opens Linker's private namespace with prefix pfx, creating it
// first when create is set. Its boundary requires Administrators, so it
// fails for any token without that group enabled.
func namespace(pfx string, create bool) (windows.Handle, error) {
	if err := procCreatePrivateNamespaceW.Find(); err != nil {
		return 0, err
	}
	bname, err := windows.UTF16PtrFromString(boundary)
	if err != nil {
		return 0, err
	}
	bd, _, e := procCreateBoundaryDescriptorW.Call(uintptr(unsafe.Pointer(bname)), 0)
	if bd == 0 {
		return 0, fmt.Errorf("boundary: %w", e)
	}
	// AddSIDToBoundaryDescriptor may move the descriptor: delete the one bd
	// names at the end, not the one it named here.
	defer func() { procDeleteBoundaryDescriptor.Call(bd) }()
	admins, err := windows.CreateWellKnownSid(windows.WinBuiltinAdministratorsSid)
	if err != nil {
		return 0, err
	}
	if ok, _, e := procAddSIDToBoundaryDescriptor.Call(uintptr(unsafe.Pointer(&bd)), uintptr(unsafe.Pointer(admins))); ok == 0 {
		return 0, fmt.Errorf("boundary: %w", e)
	}
	p, err := windows.UTF16PtrFromString(pfx)
	if err != nil {
		return 0, err
	}
	sa, err := securityAttributes()
	if err != nil {
		return 0, err
	}
	// Created by another process, which may close it between the two
	// calls: try a few times.
	for i := 0; i < 3; i++ {
		if create {
			ns, _, e := procCreatePrivateNamespaceW.Call(uintptr(unsafe.Pointer(sa)), bd, uintptr(unsafe.Pointer(p)))
			if ns != 0 {
				return windows.Handle(ns), nil
			}
			// ERROR_DUP_NAME when this process has it open already (a
			// process can hold one handle to it; held.mu keeps it so).
			if !errors.Is(e, windows.ERROR_ALREADY_EXISTS) && !errors.Is(e, windows.ERROR_DUP_NAME) {
				return 0, fmt.Errorf("namespace: %w", e)
			}
		}
		ns, _, e := procOpenPrivateNamespaceW.Call(bd, uintptr(unsafe.Pointer(p)))
		if ns != 0 {
			return windows.Handle(ns), nil
		}
		if !create || !errors.Is(e, windows.ERROR_PATH_NOT_FOUND) && !errors.Is(e, windows.ERROR_FILE_NOT_FOUND) {
			return 0, fmt.Errorf("namespace: %w", e)
		}
	}
	return 0, errors.New("namespace: comes and goes")
}

func closeNamespace(ns windows.Handle) {
	procClosePrivateNamespace.Call(uintptr(ns), 0)
}

// object is the mark's name inside the namespace pfx.
func object(pfx string) (*uint16, error) {
	return windows.UTF16PtrFromString(pfx + `\` + leaf)
}

// create makes the mark in the open namespace pfx, in one step: a mark that already
// exists, or one this process may not open, belongs to another of
// Linker's elevated processes.
func create(pfx string) (windows.Handle, error) {
	sa, err := securityAttributes()
	if err != nil {
		return 0, err
	}
	p, err := object(pfx)
	if err != nil {
		return 0, err
	}
	h, err := windows.CreateMutex(sa, false, p)
	switch {
	case errors.Is(err, windows.ERROR_ALREADY_EXISTS):
		if h != 0 {
			windows.CloseHandle(h)
		}
		return 0, core.ErrTUNOtherAccount
	case errors.Is(err, windows.ERROR_ACCESS_DENIED):
		return 0, core.ErrTUNOtherAccount
	case err != nil:
		return 0, fmt.Errorf("mark enhanced mode as on: %w", err)
	}
	return h, nil
}

// InUse reports whether another process holds the mark. It only looks:
// starting enhanced mode relies on Hold, which checks and marks in one
// step. When the namespace cannot be opened (not elevated, none made) it
// says false: nothing that is not provably the mark counts.
func InUse() bool {
	// Under the lock: a process may have Linker's namespace open only
	// once, so looking must not overlap with Hold opening it.
	held.mu.Lock()
	defer held.mu.Unlock()
	return held.n == 0 && inUse(prefix)
}

func inUse(pfx string) bool {
	ns, err := namespace(pfx, false)
	if err != nil {
		return false
	}
	defer closeNamespace(ns)
	p, err := object(pfx)
	if err != nil {
		return false
	}
	h, err := windows.OpenMutex(windows.SYNCHRONIZE, false, p)
	if err == nil {
		windows.CloseHandle(h)
		return true
	}
	return errors.Is(err, windows.ERROR_ACCESS_DENIED)
}
