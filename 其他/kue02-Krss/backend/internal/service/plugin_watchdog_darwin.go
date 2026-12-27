//go:build darwin

package service

import (
	"context"
	"os/exec"
	"strconv"
	"strings"
	"syscall"
	"time"

	"krss/backend/pkg/logger"
)

// startMemoryWatchdog 启动 Darwin RSS 采样看门狗：rlimit 在 Darwin 收不住地址空间
// （见 plugin_limits_darwin.go 实测），这里按进程组 RSS 采样，超软上限整组杀掉。
// 阈值 / 间隔由 WithPluginMemoryWatchdog 或平台默认值提供；≤0 不启动。
func (h *PluginHost) startMemoryWatchdog(p *externalPluginProcess) {
	if p == nil || h.memoryWatchdogBytes <= 0 || h.memoryWatchdogInterval <= 0 {
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	p.watchdogCancel = cancel

	go func() {
		ticker := time.NewTicker(h.memoryWatchdogInterval)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				if pidGone(p.pid) {
					return
				}
				rssKB := groupRSSKB(p.pid, p.pid)
				if rssKB <= 0 {
					continue
				}
				if rssBytes := rssKB << 10; rssBytes > h.memoryWatchdogBytes {
					logger.Warn("plugin rss over limit, killing process group",
						"module", "service", "action", "watchdog", "resource", "plugin",
						"plugin_id", p.id, "pid", p.pid, "rss_bytes", rssBytes, "limit", h.memoryWatchdogBytes)
					killPlugin(p)
					return
				}
			}
		}
	}()
}

// StartMemoryWatchdogForTest 独立起一个 RSS 看门狗（测试 seam）：超阈值整组 SIGKILL，
// 返回 cancel 函数。不复用宿主进程结构，便于直接验证采样 + 回收路径。
func StartMemoryWatchdogForTest(pid, pgid int, bytes int64, interval time.Duration) context.CancelFunc {
	ctx, cancel := context.WithCancel(context.Background())
	go func() {
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				if pidGone(pid) {
					return
				}
				rssKB := groupRSSKB(pgid, pid)
				if rssKB <= 0 {
					continue
				}
				if rssBytes := rssKB << 10; rssBytes > bytes {
					if pgid > 0 {
						_ = syscall.Kill(-pgid, syscall.SIGKILL)
					} else {
						_ = syscall.Kill(pid, syscall.SIGKILL)
					}
					return
				}
			}
		}
	}()
	return cancel
}

// groupRSSKB 采样进程组 RSS（KB）。pgid>0 时按进程组聚合所有成员；否则退回主进程。
// 读不到任何样本时返回 0（下一轮再试，不误杀）。
//
// 注意：各平台 ps 按组筛选的命令行参数不一致（macOS 的 -g/-G 都不稳），这里直接拉
// 全量 `ps -axo pid,pgid,rss`，在 Go 侧按 pgid 过滤聚合。
func groupRSSKB(pgid, pid int) int64 {
	out, err := exec.Command("/bin/ps", "-axo", "pid,pgid,rss=").Output()
	if err != nil {
		return 0
	}
	var total int64
	for _, line := range strings.Split(string(out), "\n") {
		fields := strings.Fields(line)
		if len(fields) < 3 {
			continue
		}
		procPID, _ := strconv.Atoi(fields[0])
		procPGID, _ := strconv.Atoi(fields[1])
		kb, err := strconv.ParseInt(fields[2], 10, 64)
		if err != nil {
			continue
		}
		match := pgid > 0 && procPGID == pgid
		if !match && procPID == pid {
			match = true
		}
		if match {
			total += kb
		}
	}
	return total
}
