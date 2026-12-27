//go:build linux || darwin

package service

import "syscall"

// applyHostProcessLimitsUnix 在包装进程里收紧本进程资源；所有平台先收紧通用三项，
// AS / NPROC 由平台文件按实测可用性补。单项失败不阻断启动。
func applyHostProcessLimitsUnix() {
	_ = syscall.Setrlimit(syscall.RLIMIT_NOFILE, &syscall.Rlimit{Cur: hostLimitNoFile, Max: hostLimitNoFile})
	_ = syscall.Setrlimit(syscall.RLIMIT_FSIZE, &syscall.Rlimit{Cur: hostLimitFileSize, Max: hostLimitFileSize})
	_ = syscall.Setrlimit(syscall.RLIMIT_CPU, &syscall.Rlimit{Cur: hostLimitCPUSec, Max: hostLimitCPUSec})
	setHostAddressSpaceLimit()
	setHostNprocLimit()
}
