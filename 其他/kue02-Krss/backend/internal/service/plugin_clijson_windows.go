//go:build windows

package service

import (
	"os/exec"
	"unsafe"

	"golang.org/x/sys/windows"
	"krss/backend/pkg/logger"
)

// cli-json 一次性命令的进程树回收（Windows）。
//
// 没有 POSIX 进程组语义：命令启动后挂进一个带 JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE 的
// Job Object，宿主持有的 Job 句柄在命令收尾（closeCliJSONJob）时关闭，Job 内尚未退出的
// 派生孙进程随之一并终止；超时 / 取消时 killPluginGroup 先 TerminateProcess 收主进程。
// 挂接失败只记日志、不阻断命令启动（进程已处于其它 Job / 调试器下时 AssignProcessToJobObject
// 可能失败），此时孙进程回收退化为主进程退出后的既有 Windows 行为（如实记为残留边界）。

// attachCliJSONJob 把 cli-json 子进程纳入新建 Job Object，返回宿主持有的 Job 句柄（0 = 未挂接）。
func attachCliJSONJob(cmd *exec.Cmd) uintptr {
	if cmd == nil || cmd.Process == nil {
		return 0
	}
	job, err := windows.CreateJobObject(nil, nil)
	if err != nil {
		logger.Warn("cli-json job object create failed",
			"module", "service", "action", "spawn", "resource", "plugin", "pid", cmd.Process.Pid, "error", err)
		return 0
	}
	info := windows.JOBOBJECT_EXTENDED_LIMIT_INFORMATION{
		BasicLimitInformation: windows.JOBOBJECT_BASIC_LIMIT_INFORMATION{
			LimitFlags: windows.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
		},
	}
	if _, err := windows.SetInformationJobObject(
		job, windows.JobObjectExtendedLimitInformation,
		uintptr(unsafe.Pointer(&info)), uint32(unsafe.Sizeof(info))); err != nil {
		logger.Warn("cli-json job object set limits failed",
			"module", "service", "action", "spawn", "resource", "plugin", "pid", cmd.Process.Pid, "error", err)
		_ = windows.CloseHandle(job)
		return 0
	}
	ph, err := windows.OpenProcess(processAssignJobObject, false, uint32(cmd.Process.Pid))
	if err != nil {
		logger.Warn("cli-json open process for job failed",
			"module", "service", "action", "spawn", "resource", "plugin", "pid", cmd.Process.Pid, "error", err)
		_ = windows.CloseHandle(job)
		return 0
	}
	if err := windows.AssignProcessToJobObject(job, ph); err != nil {
		logger.Warn("cli-json assign to job failed",
			"module", "service", "action", "spawn", "resource", "plugin", "pid", cmd.Process.Pid, "error", err)
		_ = windows.CloseHandle(ph)
		_ = windows.CloseHandle(job)
		return 0
	}
	_ = windows.CloseHandle(ph)
	return uintptr(job)
}

// closeCliJSONJob 关闭宿主持有的 Job 句柄：KILL_ON_JOB_CLOSE 触发后 Job 内残留派生进程退出。
func closeCliJSONJob(h uintptr) {
	if h == 0 {
		return
	}
	_ = windows.CloseHandle(windows.Handle(h))
}
