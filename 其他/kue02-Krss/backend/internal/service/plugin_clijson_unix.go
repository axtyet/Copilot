//go:build !windows

package service

import "os/exec"

// cli-json 一次性命令的进程树回收在 Unix 上由进程组承接：applyChildProcAttr 已把子进程
// 放进独立进程组（Setpgid），超时 / 取消时 killPluginGroup 按负组 ID 发 SIGKILL，孙进程一并被收。
// 这里的 Job 挂接 / 关闭钩子为空操作，仅为与 Windows 路径对齐同一组符号。

// attachCliJSONJob Unix 无 Job Object，空操作。
func attachCliJSONJob(_ *exec.Cmd) uintptr { return 0 }

// closeCliJSONJob Unix 无 Job 句柄需要释放，空操作。
func closeCliJSONJob(_ uintptr) {}
