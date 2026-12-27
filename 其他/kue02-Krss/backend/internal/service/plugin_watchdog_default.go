//go:build !windows && !darwin

package service

import "time"

// defaultMemoryWatchdog Linux 等其它 Unix 由 rlimit 收内存（RLIMIT_AS），watchdog 关闭。
// Darwin 默认值见 plugin_sandbox_darwin.go；Windows 见 plugin_proc_windows.go。
func defaultMemoryWatchdog() (int64, time.Duration) { return 0, 0 }
