//go:build darwin

package service_test

import (
	"os/exec"
	"syscall"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
)

const hogSource = `package main

import (
	"runtime"
	"time"
)

func main() {
	blobs := make([][]byte, 6)
	for i := range blobs {
		blobs[i] = make([]byte, 4<<20)
		for j := range blobs[i] {
			blobs[i][j] = byte(i)
		}
	}
	runtime.KeepAlive(blobs)
	time.Sleep(30 * time.Second)
}
`

// TestMemoryWatchdog_KillsOverLimit RSS 看门狗：占用超过软上限的进程组被整组 SIGKILL。
func TestMemoryWatchdog_KillsOverLimit(t *testing.T) {
	hog := buildTempGoBinary(t, hogSource)
	cmd := exec.Command(hog)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	require.NoError(t, cmd.Start())
	pid := cmd.Process.Pid

	// 10 MiB 阈值；helper 持 24 MiB + Go 运行时 RSS，首轮采样即超限。
	cancel := service.StartMemoryWatchdogForTest(pid, pid, 10<<20, 150*time.Millisecond)
	defer cancel()

	// Wait 回收进程（否则被杀后是僵尸，Kill(pid,0) 探测仍返回成功）。
	waitErr := make(chan error, 1)
	go func() { waitErr <- cmd.Wait() }()
	select {
	case err := <-waitErr:
		require.Error(t, err, "看门狗应杀掉超限进程")
	case <-time.After(5 * time.Second):
		_ = cmd.Process.Kill()
		require.FailNow(t, "内存超限进程未被看门狗杀掉")
	}
}
