package linkerkit

import (
	"fmt"
	"syscall"
	"unsafe"

	"golang.org/x/sys/unix"
)

// tunName asks a TUN device for its interface name (Android's VpnService
// interface; GOOS=android builds this file too).
func tunName(fd int32) (string, error) {
	var ifr [unix.IFNAMSIZ + 64]byte
	_, _, errno := unix.Syscall(unix.SYS_IOCTL, uintptr(fd), uintptr(unix.TUNGETIFF), uintptr(unsafe.Pointer(&ifr[0])))
	if errno != 0 {
		return "", fmt.Errorf("name of the TUN device: %w", errno)
	}
	return unix.ByteSliceToString(ifr[:]), nil
}

func dupFD(fd int) (int, error) { return syscall.Dup(fd) }

// UtunFileDescriptor is iOS only; -1 here.
func UtunFileDescriptor() int32 { return -1 }
