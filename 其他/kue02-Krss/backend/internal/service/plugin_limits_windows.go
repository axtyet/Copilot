//go:build windows

package service

// Windows 无 POSIX rlimit；内存 / 进程树由 Job Object 承接（plugin_proc_windows.go）。

func applyHostProcessLimitsUnix() {}
