package selfupdate

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/require"
)

func TestInstaller_TriggerRestart_StatusWriteFailureDoesNotBlockRestart(t *testing.T) {
	// 用「文件当 dataDir」让 update-state.env 写入必然失败（ENOTDIR）。
	badDataDir := filepath.Join(t.TempDir(), "not-a-dir")
	require.NoError(t, os.WriteFile(badDataDir, []byte("x"), 0o644))

	restarted := false
	inst := &Installer{cfg: InstallerConfig{
		DataDir: badDataDir,
		Restart: func() { restarted = true },
	}}
	plan := InstallPlan{
		Manifest: Manifest{Version: "1.4.7"},
		Asset:    ManifestAsset{Size: 1},
	}
	inst.triggerRestart(context.Background(), plan)
	require.True(t, restarted, "restarting 状态写入失败不得阻断 Restart()")
}

// 黑盒无法稳定停在中间阶段：白盒验证取消只允许 downloading，其余阶段一律 ErrCancelTooLate。
func TestInstaller_Cancel_OnlyDownloadingAllowed(t *testing.T) {
	for _, phase := range []string{
		StateVerifying,
		StateExtracting,
		StateBackingUp,
		StateSwitching,
		StateRestarting,
	} {
		t.Run(phase, func(t *testing.T) {
			called := false
			inst := &Installer{running: true, phase: phase, cancel: func() { called = true }}
			require.ErrorIs(t, inst.Cancel(), ErrCancelTooLate)
			require.False(t, called, "非下载阶段不应触发取消信号")
		})
	}

	t.Run("downloading", func(t *testing.T) {
		called := false
		inst := &Installer{running: true, phase: StateDownloading, cancel: func() { called = true }}
		require.NoError(t, inst.Cancel())
		require.True(t, called)
	})

	t.Run("not running", func(t *testing.T) {
		inst := &Installer{}
		require.ErrorIs(t, inst.Cancel(), ErrInstallNotRunning)
	})
}
