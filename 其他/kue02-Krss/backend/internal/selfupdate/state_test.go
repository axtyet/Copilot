package selfupdate_test

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/selfupdate"
)

func TestStateFilesRoundTrip(t *testing.T) {
	dataDir := t.TempDir()

	require.Empty(t, selfupdate.ReadCurrentVersion(dataDir))
	require.NoError(t, selfupdate.WriteCurrentVersion(dataDir, "1.4.7-dev.9+abc1234"))
	require.Equal(t, "1.4.7-dev.9+abc1234", selfupdate.ReadCurrentVersion(dataDir))

	// 写 current 不接受路径字符（防目录穿越）
	require.Error(t, selfupdate.WriteCurrentVersion(dataDir, "../x"))

	require.NoError(t, selfupdate.WritePending(dataDir, selfupdate.PendingUpdate{
		From:    "1.4.6",
		To:      "1.4.7-dev.9+abc1234",
		Attempt: 0,
		Backup:  filepath.Join(dataDir, "backups", "krss-1.4.6-20261225-100000.db"),
		DB:      filepath.Join(dataDir, "krss.db"),
	}))
	p, ok, err := selfupdate.ReadPending(dataDir)
	require.NoError(t, err)
	require.True(t, ok)
	require.Equal(t, "1.4.6", p.From)
	require.Equal(t, "1.4.7-dev.9+abc1234", p.To)
	require.Equal(t, 0, p.Attempt)
	require.Contains(t, p.Backup, "krss-1.4.6-")
	require.Equal(t, filepath.Join(dataDir, "krss.db"), p.DB)

	require.NoError(t, selfupdate.WriteResult(dataDir, selfupdate.UpdateResult{
		Result: selfupdate.ResultRolledBack,
		From:   "1.4.6",
		To:     "1.4.7-dev.9+abc1234",
		Reason: "new version failed to start",
		Backup: p.Backup,
	}))
	r := selfupdate.ReadResult(dataDir)
	require.NotNil(t, r)
	require.Equal(t, selfupdate.ResultRolledBack, r.Result)
	require.Equal(t, "new version failed to start", r.Reason)
	require.NotEmpty(t, r.UpdatedAt)

	require.Equal(t, selfupdate.StateIdle, selfupdate.ReadStatus(dataDir).State)
	require.NoError(t, selfupdate.WriteStatus(dataDir, selfupdate.UpdateStatus{
		State:           selfupdate.StateDownloading,
		Progress:        42,
		DownloadedBytes: 1024,
		TotalBytes:      4096,
		TargetVersion:   "1.4.7-dev.9+abc1234",
	}))
	st := selfupdate.ReadStatus(dataDir)
	require.Equal(t, selfupdate.StateDownloading, st.State)
	require.Equal(t, 42, st.Progress)
	require.Equal(t, int64(1024), st.DownloadedBytes)
	require.Equal(t, "1.4.7-dev.9+abc1234", st.TargetVersion)

	// 值里带换行会被拒绝（避免 env 文件被注入额外键）
	require.Error(t, selfupdate.WritePending(dataDir, selfupdate.PendingUpdate{From: "1.4.6\nATTEMPT=9"}))
}

func TestMarkBootSuccess_ConfirmsPending(t *testing.T) {
	dataDir := t.TempDir()
	require.NoError(t, selfupdate.WritePending(dataDir, selfupdate.PendingUpdate{
		From: "1.4.6", To: "1.4.7-dev.9+abc1234", Attempt: 1,
		Backup: "/data/backups/krss-1.4.6.db",
	}))
	require.NoError(t, selfupdate.WriteStatus(dataDir, selfupdate.UpdateStatus{
		State: selfupdate.StateRestarting, Progress: 100, TargetVersion: "1.4.7-dev.9+abc1234",
	}))

	selfupdate.MarkBootSuccess(dataDir)

	_, ok, err := selfupdate.ReadPending(dataDir)
	require.NoError(t, err)
	require.False(t, ok, "启动成功后必须删掉 pending，否则下次重启会被当成失败回滚")

	res := selfupdate.ReadResult(dataDir)
	require.NotNil(t, res)
	require.Equal(t, selfupdate.ResultOK, res.Result)
	require.Equal(t, "1.4.6", res.From)
	require.Equal(t, "1.4.7-dev.9+abc1234", res.To)
	require.Equal(t, "/data/backups/krss-1.4.6.db", res.Backup)

	st := selfupdate.ReadStatus(dataDir)
	require.Equal(t, selfupdate.StateIdle, st.State)
	require.Equal(t, 100, st.Progress)
}

func TestMarkBootSuccess_ResetsStuckStateWithoutPending(t *testing.T) {
	dataDir := t.TempDir()
	require.NoError(t, selfupdate.WriteStatus(dataDir, selfupdate.UpdateStatus{
		State: selfupdate.StateSwitching, Progress: 100, TargetVersion: "1.4.7",
	}))
	// 没有 pending（切换前进程就退出了）→ 状态自愈为 idle，且不伪造 result
	selfupdate.MarkBootSuccess(dataDir)
	st := selfupdate.ReadStatus(dataDir)
	require.Equal(t, selfupdate.StateIdle, st.State)
	require.Nil(t, selfupdate.ReadResult(dataDir))

	// failed 状态要保留给 UI 看，不能自动抹掉
	require.NoError(t, selfupdate.WriteStatus(dataDir, selfupdate.UpdateStatus{
		State: selfupdate.StateFailed, Error: "sha256 mismatch",
	}))
	selfupdate.MarkBootSuccess(dataDir)
	st = selfupdate.ReadStatus(dataDir)
	require.Equal(t, selfupdate.StateFailed, st.State)
	require.Equal(t, "sha256 mismatch", st.Error)
}

func TestReadPending_MissingFile(t *testing.T) {
	_, ok, err := selfupdate.ReadPending(t.TempDir())
	require.NoError(t, err)
	require.False(t, ok)
}

func TestWriteEnvFile_IgnoresGarbageButKeepsGoodLines(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "x.env")
	require.NoError(t, os.WriteFile(path, []byte("# comment\nA=1\ngarbage\nB=two=three\n"), 0o644))
	env := selfupdate.ReadEnvFile(path)
	require.Equal(t, "1", env["A"])
	require.Equal(t, "two=three", env["B"])
	require.Len(t, env, 2)
}