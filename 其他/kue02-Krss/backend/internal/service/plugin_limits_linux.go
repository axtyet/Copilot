//go:build linux

package service

import "syscall"

// 宿主侧地址空间 / 进程数上限（Linux 可设；取值与 SDK 自限默认值对齐）。
//
// RLIMIT_NPROC 按「真实 UID 名下全部进程 / 线程」计费，不能压到 64：GitHub Actions
// ubuntu runner 上该 UID 已有上百线程，包装进程 exec 出来的 Go 插件启动建线程直接
// EAGAIN（runtime: failed to create new OS thread / fatal error: newosproc）。上调到
// 4096 既兼容 Go 运行时建线程与同 UID 现有进程，仍保留 fork 炸弹的粗上限；精确进程数
// 限制留给后续 Linux cgroup pids.max。
const (
	hostLimitAddressSpace uint64 = 2 << 30
	hostLimitNproc        uint64 = 4096
)

// rlimitNproc = Linux RLIMIT_NPROC（Go syscall 未导出该常量，取内核值 6）。
const rlimitNproc = 6

// setHostNprocLimit 限制本进程可派生的进程数（Linux RLIMIT_NPROC）。
func setHostNprocLimit() {
	_ = syscall.Setrlimit(rlimitNproc, &syscall.Rlimit{Cur: hostLimitNproc, Max: hostLimitNproc})
}

// setHostAddressSpaceLimit 限制地址空间（Linux RLIMIT_AS，2 GiB）。
func setHostAddressSpaceLimit() {
	_ = syscall.Setrlimit(syscall.RLIMIT_AS, &syscall.Rlimit{Cur: hostLimitAddressSpace, Max: hostLimitAddressSpace})
}
