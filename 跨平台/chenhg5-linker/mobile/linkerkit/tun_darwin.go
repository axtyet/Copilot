package linkerkit

import (
	"syscall"

	"golang.org/x/sys/unix"
)

// tunName asks the utun control socket for its interface name.
func tunName(fd int32) (string, error) {
	return unix.GetsockoptString(int(fd),
		2, // SYSPROTO_CONTROL
		2, // UTUN_OPT_IFNAME
	)
}

func dupFD(fd int) (int, error) { return syscall.Dup(fd) }

// UtunFileDescriptor finds the Packet Tunnel's utun socket among the
// process's file descriptors, for when NEPacketTunnelFlow does not expose
// it; -1 when there is none. The approach is wireguard-apple's.
func UtunFileDescriptor() int32 {
	info := &unix.CtlInfo{}
	copy(info.Name[:], "com.apple.net.utun_control")
	for fd := 0; fd < 1024; fd++ {
		addr, err := unix.Getpeername(fd)
		if err != nil {
			continue
		}
		ctl, ok := addr.(*unix.SockaddrCtl)
		if !ok {
			continue
		}
		if info.Id == 0 {
			if err := unix.IoctlCtlInfo(fd, info); err != nil {
				continue
			}
		}
		if ctl.ID == info.Id {
			return int32(fd)
		}
	}
	return -1
}
