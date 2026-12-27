//go:build windows

package service

import (
	"fmt"
	"os"
)

// RunPluginWrapper Windows 不使用 re-exec 包装进程（进程树 / 内存由 Job Object 承接）；
// 这个入口只作占位，正常不会被调到。
func RunPluginWrapper() {
	fmt.Fprintln(os.Stderr, "krss plugin wrap: Windows 不支持包装进程入口")
	os.Exit(1)
}
