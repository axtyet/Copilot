//go:build !windows

package service

import (
	"fmt"
	"os"
	"syscall"
)

// RunPluginWrapper 包装进程入口（Unix）：先收紧本进程 rlimit，再 syscall.Exec 替换成插件。
// 由 cmd/server/main.go 在启动早期识别 KRSS_PLUGIN_WRAP 标记后调用。
// rlimit / 进程组 / stdio / env / cwd 跨 exec 保留；包装进程即插件进程，不残留额外父进程。
func RunPluginWrapper() {
	target := wrapperTargetArgv()
	if target == "" {
		fmt.Fprintln(os.Stderr, "krss plugin wrap: 缺少目标插件路径")
		os.Exit(1)
	}
	applyHostProcessLimits(remoteAccessFromEnv())
	if err := syscall.Exec(target, []string{target}, os.Environ()); err != nil {
		fmt.Fprintf(os.Stderr, "krss plugin wrap: exec %s: %v\n", target, err)
		os.Exit(1)
	}
}
