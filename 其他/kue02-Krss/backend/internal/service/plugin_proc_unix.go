//go:build !windows

// 插件进程的平台相关隔离实现（macOS / Linux 等 Unix）。
//
// 进程边界：每个插件进独立进程组（Setpgid, pgid = 子进程 pid）。停用 / 强杀时
// 按整组发信号，插件自己 fork 出来的孙进程一并被收走，避免主进程被信号打掉后
// 派生进程残留逃逸。Windows 路径见 plugin_proc_windows.go。

package service

import (
	"os/exec"
	"syscall"

	"krss/backend/pkg/logger"
)

// 跨平台信号编号（Unix 语义；Windows 路径只用于决定是否 TerminateProcess）。
const (
	pluginSigTerm = int(syscall.SIGTERM)
	pluginSigKill = int(syscall.SIGKILL)
)

// applyChildProcAttr 把插件子进程放进独立进程组：Pgid=0 ⇒ 新进程组 ID = 子进程 pid。
func applyChildProcAttr(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
}

// buildPluginCommand 组装插件启动命令（Unix）：优先 re-exec 自身包装进程强制 rlimit；
// Darwin 上 sandbox-exec 可用时外层再套沙箱 profile。remoteAccess/localNetwork 控制 profile 放宽。
func (h *PluginHost) buildPluginCommand(p *externalPluginProcess, entry string, remoteAccess, localNetwork bool) (*exec.Cmd, error) {
	argv, err := h.pluginLaunchArgv(p, entry, remoteAccess, localNetwork)
	if err != nil {
		return nil, err
	}
	return exec.Command(argv[0], argv[1:]...), nil
}

// pluginLaunchArgv 计算启动 argv。包装二进制取不到时退回直接 exec（不阻断启动，记日志）。
func (h *PluginHost) pluginLaunchArgv(p *externalPluginProcess, entry string, remoteAccess, localNetwork bool) ([]string, error) {
	wrapper := h.resolveWrapperBinary()
	var argv []string
	if wrapper != "" {
		argv = []string{wrapper, wrapFlag, entry}
	} else {
		logger.Warn("plugin wrapper binary unavailable, fallback direct exec",
			"module", "service", "action", "spawn", "resource", "plugin", "plugin_id", p.id)
		argv = []string{entry}
	}
	if sandboxExecAvailable() {
		profile, err := h.writeSandboxProfile(p.dir, remoteAccess, localNetwork)
		if err != nil {
			logger.Warn("plugin sandbox profile 生成失败，退回无沙箱直启",
				"module", "service", "action", "spawn", "resource", "plugin", "plugin_id", p.id, "error", err)
		} else if profile != "" {
			argv = append([]string{sandboxExecPath, "-f", profile}, argv...)
		}
	}
	return argv, nil
}

// attachPluginJob Unix 无 Job Object，空操作（进程树由进程组信号回收）。
func attachPluginJob(p *externalPluginProcess, cmd *exec.Cmd) {}

// cleanupPluginProc 进程收尾：停 RSS 看门狗（Unix 无 Job Object 句柄需要释放）。
func cleanupPluginProc(p *externalPluginProcess) {
	if p != nil && p.watchdogCancel != nil {
		p.watchdogCancel()
		p.watchdogCancel = nil
	}
}

// signalPlugin 向插件整棵进程组发信号。pgid 已记录时按负组 ID 定位整组，
// 否则退回主进程（兼容老进程记录 / 平台退化路径）。
func signalPlugin(p *externalPluginProcess, sig int) {
	if p == nil {
		return
	}
	if p.pgid > 0 {
		_ = syscall.Kill(-p.pgid, syscall.Signal(sig))
		return
	}
	if p.pid > 0 {
		_ = syscall.Kill(p.pid, syscall.Signal(sig))
	}
}

// killPlugin 强杀插件整棵进程组（SIGKILL，不可捕获）。
func killPlugin(p *externalPluginProcess) {
	if p == nil {
		return
	}
	if p.pgid > 0 {
		_ = syscall.Kill(-p.pgid, syscall.SIGKILL)
		return
	}
	if p.pid > 0 {
		_ = syscall.Kill(p.pid, syscall.SIGKILL)
	}
}

// processAlive 进程是否还存在（ESRCH = 没有这个进程，视为已退出）。
// 只探测、不发信号。
func processAlive(pid int) bool {
	if pid <= 0 {
		return false
	}
	err := syscall.Kill(pid, 0)
	return err != syscall.ESRCH
}

// killPluginGroup 按进程组强杀一次性命令（cli-json 超时 / 取消时回收整棵进程树）。
func killPluginGroup(pid int) {
	if pid <= 0 {
		return
	}
	_ = syscall.Kill(-pid, syscall.SIGKILL)
}
