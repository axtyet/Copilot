//go:build windows

package service

// Windows 无 POSIX rlimit；内存 / 进程树由 Job Object 承接（plugin_proc_windows.go）。
// remoteAccess 参数预留（Windows 资源限制策略不变）。

func applyHostProcessLimitsUnix(_ bool) {}
