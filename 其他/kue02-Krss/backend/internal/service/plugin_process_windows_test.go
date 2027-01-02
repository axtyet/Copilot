//go:build windows

package service_test

import "syscall"

// processAlivePID 测试侧探测进程是否存在（Windows：OpenProcess 查询句柄，与宿主 processAlive 同语义）。
func processAlivePID(pid int) bool {
	if pid <= 0 {
		return false
	}
	h, err := syscall.OpenProcess(0x1000, false, uint32(pid))
	if err != nil {
		return false
	}
	_ = syscall.CloseHandle(h)
	return true
}

// processGone 进程是否已退出。
func processGone(pid int) bool {
	return !processAlivePID(pid)
}
