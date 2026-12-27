//go:build darwin

package service

// Darwin（macOS arm64）rlimit 实测结论（本机实验，2026-12）：
//
//	RLIMIT_AS(5)     Setrlimit 返回 EINVAL，不可设；
//	RLIMIT_DATA(2)   Setrlimit 返回 EINVAL，不可设；
//	RLIMIT_RSS(6)    可设但内核不强制执行：把 RSS 限到 16 MiB 后继续分配 64 MiB 不被杀；
//	RLIMIT_NPROC(7)  可设，但计数按「真实 UID 名下全部进程」系统统计：桌面用户已有数百上千
//	                  进程，把 Cur 压到 64 后第一次 fork 即 EAGAIN（resource temporarily
//	                  unavailable），等于禁用插件派生子进程，误伤诚实插件；不作插件侧收紧项。
//	RLIMIT_NOFILE / FSIZE / CPU 可设且生效。
//
// 因此 Darwin 上地址空间 / 内存不走 rlimit，改由宿主侧 RSS 采样 watchdog 兜底
// （plugin_watchdog_darwin.go）；进程数不在 Darwin 上收紧。残留边界见 docs/plugins/security.md。

// setHostAddressSpaceLimit Darwin 不可设 RLIMIT_AS/DATA，内存由 RSS watchdog 兜底。
func setHostAddressSpaceLimit() {}

// setHostNprocLimit Darwin 的 RLIMIT_NPROC 按系统 UID 进程数计费，低 Cur 会立刻 EAGAIN，跳过。
func setHostNprocLimit() {}
