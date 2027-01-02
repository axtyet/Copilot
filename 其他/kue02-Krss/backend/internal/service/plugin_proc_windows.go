//go:build windows

// 插件进程的平台相关隔离实现（Windows）。
//
// Windows 没有 POSIX 进程组 / 信号语义：主进程用 TerminateProcess 收；进程树级回收与
// 内存上限由 Job Object 承接 —— 进程启动后加入带 KILL_ON_JOB_CLOSE 的 Job，关闭宿主
// 持有的 Job 句柄时，Job 内所有派生进程一并终止；并设置单进程内存上限。

package service

import (
	"os/exec"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
	"krss/backend/pkg/logger"
)

// 跨平台信号编号（Windows 路径不解读信号值，只决定是否终止进程）。
const (
	pluginSigTerm = 15
	pluginSigKill = 9
)

// windowsJobMemoryLimit 单插件进程内存上限（字节），对齐 Unix RLIMIT_AS 默认值 2 GiB。
const windowsJobMemoryLimit uintptr = 2 << 30

// processAssignJobObject OpenProcess 权限位：把进程加入 Job Object 所需访问权。
const processAssignJobObject = 0x00020000

// processTerminate OpenProcess 权限位：终止进程所需访问权。
const processTerminate = 0x0001

// defaultMemoryWatchdog Windows 内存 / 进程树由 Job Object 承接，RSS 看门狗关闭。
func defaultMemoryWatchdog() (int64, time.Duration) { return 0, 0 }

// applyChildProcAttr Windows 下无可设的进程组属性，留空；进程归属在 Start 后挂 Job。
func applyChildProcAttr(cmd *exec.Cmd) {}

// buildPluginCommand 组装插件启动命令（Windows）：直起插件二进制，Job 在 attachPluginJob 挂接。
// remoteAccess / localNetwork 参数预留（Windows 沙箱 / rlimit 策略不变，见 plugin_wrap_windows.go）。
func (h *PluginHost) buildPluginCommand(p *externalPluginProcess, entry string, remoteAccess, localNetwork bool) (*exec.Cmd, error) {
	return exec.Command(entry), nil
}

// attachPluginJob 进程启动后把它纳入 Job Object：KILL_ON_JOB_CLOSE 保证句柄关闭时
// 派生孙进程一并退出；PROCESS_MEMORY 上限收内存。挂接失败只记日志，不阻断启动
// （进程已处于其它 Job / 调试器下时 AssignProcessToJobObject 可能失败）。
func attachPluginJob(p *externalPluginProcess, cmd *exec.Cmd) {
	if p == nil || cmd == nil || cmd.Process == nil {
		return
	}
	job, err := windows.CreateJobObject(nil, nil)
	if err != nil {
		logger.Warn("plugin job object create failed",
			"module", "service", "action", "spawn", "resource", "plugin", "plugin_id", p.id, "error", err)
		return
	}
	info := windows.JOBOBJECT_EXTENDED_LIMIT_INFORMATION{
		BasicLimitInformation: windows.JOBOBJECT_BASIC_LIMIT_INFORMATION{
			LimitFlags: windows.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE |
				windows.JOB_OBJECT_LIMIT_PROCESS_MEMORY,
		},
		ProcessMemoryLimit: windowsJobMemoryLimit,
	}
	if _, err := windows.SetInformationJobObject(
		job, windows.JobObjectExtendedLimitInformation,
		uintptr(unsafe.Pointer(&info)), uint32(unsafe.Sizeof(info))); err != nil {
		logger.Warn("plugin job object set limits failed",
			"module", "service", "action", "spawn", "resource", "plugin", "plugin_id", p.id, "error", err)
		_ = windows.CloseHandle(job)
		return
	}
	ph, err := windows.OpenProcess(processAssignJobObject, false, uint32(cmd.Process.Pid))
	if err != nil {
		logger.Warn("plugin open process for job failed",
			"module", "service", "action", "spawn", "resource", "plugin", "plugin_id", p.id, "error", err)
		_ = windows.CloseHandle(job)
		return
	}
	if err := windows.AssignProcessToJobObject(job, ph); err != nil {
		logger.Warn("plugin assign to job failed",
			"module", "service", "action", "spawn", "resource", "plugin", "plugin_id", p.id, "error", err)
		_ = windows.CloseHandle(ph)
		_ = windows.CloseHandle(job)
		return
	}
	_ = windows.CloseHandle(ph)
	p.jobHandle = uintptr(job)
}

// cleanupPluginProc 停看门狗并关闭 Job 句柄：KILL_ON_JOB_CLOSE 触发后 Job 内残留派生进程退出。
func cleanupPluginProc(p *externalPluginProcess) {
	if p == nil {
		return
	}
	if p.watchdogCancel != nil {
		p.watchdogCancel()
		p.watchdogCancel = nil
	}
	if p.jobHandle != 0 {
		_ = windows.CloseHandle(windows.Handle(p.jobHandle))
		p.jobHandle = 0
	}
}

// signalPlugin 终止插件主进程；Windows 无法向进程组发 POSIX 信号，孙进程由 Job 回收。
func signalPlugin(p *externalPluginProcess, sig int) {
	if p == nil || p.cmd == nil || p.cmd.Process == nil {
		return
	}
	_ = p.cmd.Process.Kill()
}

// killPlugin 强杀插件主进程；残留派生进程在 Job 句柄关闭时被回收。
func killPlugin(p *externalPluginProcess) { signalPlugin(p, pluginSigKill) }

// processAlive 用 OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION) 探测进程是否存在。
func processAlive(pid int) bool {
	if pid <= 0 {
		return false
	}
	h, err := syscall.OpenProcess(0x1000, false, uint32(pid))
	if err != nil {
		return false
	}
	syscall.CloseHandle(h)
	return true
}

// killPluginGroup Windows 无 POSIX 进程组语义：先 TerminateProcess 收主进程；派生孙进程
// 由 Job Object（attachPluginJob / attachCliJSONJob）在句柄关闭时按 KILL_ON_JOB_CLOSE 回收。
// 挂 Job 失败时孙进程回收退化为既有 Windows 行为（见 plugin_clijson_windows.go 注释）。
func killPluginGroup(pid int) {
	if pid <= 0 {
		return
	}
	h, err := windows.OpenProcess(processTerminate, false, uint32(pid))
	if err != nil {
		return
	}
	defer windows.CloseHandle(h)
	_ = windows.TerminateProcess(h, 1)
}
