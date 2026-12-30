//go:build linux || darwin

package service

import "syscall"

// applyHostProcessLimitsUnix 在包装进程里收紧本进程资源；所有平台先收紧 NOFILE / FSIZE，
// CPU / AS 仅普通插件设置，NPROC 由平台文件按实测可用性补。单项失败不阻断启动。
// remoteAccess=true 时跳过 CPU / AS（长驻隧道进程），NOFILE / FSIZE / NPROC 仍收紧。
func applyHostProcessLimitsUnix(remoteAccess bool) {
	_ = syscall.Setrlimit(syscall.RLIMIT_NOFILE, &syscall.Rlimit{Cur: hostLimitNoFile, Max: hostLimitNoFile})
	_ = syscall.Setrlimit(syscall.RLIMIT_FSIZE, &syscall.Rlimit{Cur: hostLimitFileSize, Max: hostLimitFileSize})
	if !remoteAccess {
		_ = syscall.Setrlimit(syscall.RLIMIT_CPU, &syscall.Rlimit{Cur: hostLimitCPUSec, Max: hostLimitCPUSec})
		setHostAddressSpaceLimit()
	}
	setHostNprocLimit()
}
