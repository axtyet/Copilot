//go:build !windows

package service_test

import (
	"context"
	"os"
	"syscall"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

// processAlivePID 测试侧探测进程是否存在（Unix：signal 0；与宿主 processAlive 同语义）。
func processAlivePID(pid int) bool {
	if pid <= 0 {
		return false
	}
	err := syscall.Kill(pid, 0)
	return err != syscall.ESRCH
}

// processGone 进程是否已退出（ESRCH = 没有这个进程；EPERM 也算没了权限之外还活着，不算退出）。
func processGone(pid int) bool {
	if pid <= 0 {
		return true
	}
	err := syscall.Kill(pid, 0)
	return err == syscall.ESRCH
}

// TestPluginHost_ProcessGroupIsolated 插件进独立进程组：pgid = 子进程 pid，且与宿主进程不同组。
func TestPluginHost_ProcessGroupIsolated(t *testing.T) {
	ctx := context.Background()
	pluginsDir := shortTempDir(t)
	reg := plugin.NewRegistry()
	repo := newFakePluginRepo()
	host := newTestHost(t, pluginsDir, reg, repo)
	svc := service.NewPluginService(reg, repo, newSettingsStub(), service.WithPluginHost(host))

	installExternalPlugin(t, pluginsDir, "demo-ext", pluginsrvBinary(t), true)
	require.NoError(t, host.Ensure(ctx))
	_, err := svc.SetEnabled(ctx, "demo-ext", true)
	require.NoError(t, err)

	st, ok := host.State("demo-ext")
	require.True(t, ok)
	require.NotZero(t, st.PID)

	pgid, err := syscall.Getpgid(st.PID)
	require.NoError(t, err)
	require.Equal(t, st.PID, pgid, "Setpgid 且 Pgid=0 ⇒ 进程组 ID 等于子进程 pid")
	require.NotEqual(t, os.Getpid(), pgid, "插件进程组与宿主进程组不同")
}
