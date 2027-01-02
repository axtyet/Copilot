//go:build darwin || linux

package helper

import "golang.org/x/sys/unix"

// maxOpenFilesScan bounds openFiles' scan where the limit is huge.
const maxOpenFilesScan = 1 << 20

// openFiles is how many file descriptors this process has open and the
// most it may have (0 when unlimited or unknown). It opens none itself, so
// it still answers when they have run out.
func openFiles() (open, limit int) {
	scan := maxOpenFilesScan
	var r unix.Rlimit
	if err := unix.Getrlimit(unix.RLIMIT_NOFILE, &r); err == nil && r.Cur < 1<<31-1 {
		limit = int(r.Cur)
		scan = min(scan, limit)
	}
	for fd := range scan {
		if _, err := unix.FcntlInt(uintptr(fd), unix.F_GETFD, 0); err == nil {
			open++
		}
	}
	return open, limit
}
