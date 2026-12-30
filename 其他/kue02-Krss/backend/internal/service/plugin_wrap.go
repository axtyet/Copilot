// 宿主 re-exec 包装进程：强制资源限制 / 文件系统隔离的宿主侧入口。
//
// 思路（见 docs/plugins/security.md §2.4）：Go 标准库 exec.Cmd 不提供子进程 rlimit 钩子，
// 宿主直接 spawn 第三方插件二进制时无法在 exec 前收紧它；旧版 SDK 编译的插件进程内也不
// 自限。这里把宿主自己的可执行文件作为极轻量包装进程再 exec 一次：
//
//	宿主 spawn [包装二进制, --krss-plugin-wrap, <插件二进制>]
//	  包装进程识别 KRSS_PLUGIN_WRAP=1 ⇒ 先 applyHostProcessLimits(remoteAccess) 收紧本进程 rlimit，
//	  再 syscall.Exec 替换成插件二进制；rlimit / 进程组 / stdio / env / cwd 跨 exec 保留，
//	  不残留额外父进程（Unix 语义下包装进程即插件进程本身）。
//
// 包装入口由 cmd/server/main.go 启动早期识别环境标记后调用 RunPluginWrapper。

package service

import (
	"os"
	"strings"
)

// 包装进程识别用的环境变量与命令行标记。
const (
	// envPluginWrap 非空 ⇒ 当前进程是宿主 re-exec 出来的包装进程。
	envPluginWrap = "KRSS_PLUGIN_WRAP"
	// envPluginTarget 包装进程要替换成的插件二进制绝对路径（也可从标记后第一个参数取）。
	envPluginTarget = "KRSS_PLUGIN_TARGET"
	// envPluginRemoteAccess = 1 ⇒ 远程访问隧道插件：包装进程跳过 CPU / 地址空间自限（与 SDK 口径一致）。
	envPluginRemoteAccess = "KRSS_PLUGIN_REMOTE_ACCESS"
	// wrapFlag 包装进程在 argv 里的标记（位置固定，便于肉眼排障）。
	wrapFlag = "--krss-plugin-wrap"
)

// remoteAccessFromEnv 判断当前包装进程是否被标记为远程访问插件（长驻隧道进程）。
// 口径与 SDK serve.go 一致：去空白后等于 "1"。
func remoteAccessFromEnv() bool {
	return strings.TrimSpace(os.Getenv(envPluginRemoteAccess)) == "1"
}

// wrapperEnabled 判断当前进程是否被宿主当作包装进程拉起。
func wrapperEnabled() bool {
	return strings.TrimSpace(os.Getenv(envPluginWrap)) != ""
}

// WrapperEnabled 导出给 main.go 启动早期识别包装进程。
func WrapperEnabled() bool { return wrapperEnabled() }

// resolveWrapperBinary 取包装进程用的自身可执行文件路径。
// 测试可通过 WithPluginWrapperBinary 注入编好的 server 二进制（go test 下 os.Executable
// 返回的是测试二进制，没有包装分支，不能直接复用）。取不到时返回空串，调用方退回直接 exec。
func (h *PluginHost) resolveWrapperBinary() string {
	if h.wrapperBin != "" {
		return h.wrapperBin
	}
	// go test 下当前进程是测试二进制（带 -test.* 参数），没有包装分支，退回直接 exec，
	// 避免递归拉起测试套件。
	if isTestBinary() {
		return ""
	}
	if exe, err := os.Executable(); err == nil && exe != "" {
		return exe
	}
	return ""
}

// isTestBinary 判断当前进程是否为 go test 编译出的测试二进制（参数带 -test.* 标记）。
func isTestBinary() bool {
	for _, a := range os.Args[1:] {
		if strings.HasPrefix(a, "-test.") {
			return true
		}
	}
	return false
}

// wrapperTargetArgv 从环境变量 / argv 解析包装进程要替换成的目标路径。
func wrapperTargetArgv() string {
	if t := strings.TrimSpace(os.Getenv(envPluginTarget)); t != "" {
		return t
	}
	args := os.Args
	for i, a := range args {
		if a == wrapFlag && i+1 < len(args) {
			return strings.TrimSpace(args[i+1])
		}
	}
	return ""
}
