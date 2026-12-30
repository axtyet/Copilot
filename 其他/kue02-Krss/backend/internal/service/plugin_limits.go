// 插件进程资源限制（宿主侧强制，Unix rlimit）。
//
// 背景：Go 标准库 os/exec 不提供子进程 rlimit 钩子，宿主直接 spawn 第三方插件二进制时
// 无法在 exec 前收紧它的 rlimit。旧版 SDK 编译的插件进程内也不会自限。本批改为：宿主把
// 自己的可执行文件作为极轻量包装进程 re-exec（见 plugin_wrap.go），包装进程在替换成插件
// 二进制之前先按这里的常量收紧本进程 rlimit，再 syscall.Exec 成插件；rlimit 跨 exec 保留，
// 于是无论插件链接的是哪一版 SDK，启动即受限。
//
// 取值与 sdk/limits_unix.go 的 SDK 自限默认值对齐（NOFILE / FSIZE / CPU / AS，Linux 另有 NPROC），
// 两侧保持同一口径；这里不改动 SDK 导出 API。平台可用性与实测结论见各 limits_*.go 与
// docs/plugins/security.md §2.4。

package service

// 宿主侧强制的资源上限（对齐 SDK 自限默认值，保守值避免误伤正常插件）。
const (
	// hostLimitNoFile 打开文件描述符上限。
	hostLimitNoFile uint64 = 1024
	// hostLimitFileSize 单文件写入大小上限（64 MiB）。
	hostLimitFileSize uint64 = 64 << 20
	// hostLimitCPUSec 累计 CPU 时间上限（秒）。
	hostLimitCPUSec uint64 = 300
)

// applyHostProcessLimits 在包装进程里收紧本进程 rlimit，随后由调用方 syscall.Exec 成插件。
// 单项失败不阻断启动（受限环境下 rlimit 可能被宿主策略覆盖，记日志由宿主排障）。
// remoteAccess=true（远程访问隧道插件）时跳过 CPU / 地址空间自限（长驻隧道嵌入 cloudflared /
// tsnet，累计 CPU 300s 会误杀、2 GiB 地址空间也不够用）；NOFILE / FSIZE / NPROC 与内存看门狗保留。
// 平台实现分发到 limits_linux.go / limits_darwin.go / limits_other.go。
func applyHostProcessLimits(remoteAccess bool) {
	applyHostProcessLimitsUnix(remoteAccess)
}
