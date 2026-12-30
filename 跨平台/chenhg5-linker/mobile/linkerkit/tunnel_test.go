package linkerkit

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"testing"

	"github.com/chenhg5/linker/internal/core/remote"
	"github.com/chenhg5/linker/internal/core/singbox"
)

// A Reload that cannot read its config fails without stopping the core,
// and Running says so; after Close nothing runs.
func TestTunnelRunningAfterFailedReload(t *testing.T) {
	dir, err := os.MkdirTemp("", "lk") // unix sockets want a short path
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	port := freePort(t)
	cfg := fmt.Sprintf(`{"log":{"level":"error"},"inbounds":[{"type":"mixed","tag":"tun-in","listen":"127.0.0.1","listen_port":%d}],"outbounds":[{"type":"direct","tag":"DIRECT"}],"route":{"final":"DIRECT"}}`, port)
	old := loadConfig
	t.Cleanup(func() { loadConfig = old })
	loadConfig = func(string) ([]byte, error) { return []byte(cfg), nil }

	tun, err := startTunnel(dir, singbox.New())
	if err != nil {
		t.Fatal(err)
	}
	if !tun.Running() {
		t.Fatal("not running after start")
	}
	loadConfig = func(string) ([]byte, error) { return nil, errors.New("gone") }
	if err := tun.Reload(); err == nil {
		t.Fatal("reload without a config succeeded")
	}
	if !tun.Running() {
		t.Fatal("a reload that could not read its config stopped the core")
	}
	if err := tun.Close(); err != nil {
		t.Fatal(err)
	}
	if tun.Running() {
		t.Fatal("running after Close")
	}
}

// The tunnel's samples reach the app over the control socket, are saved
// when it stops (and sleeps), and a new tunnel starts with them, so the
// moments before iOS ended a tunnel are still there.
func TestTunnelPerfSamples(t *testing.T) {
	dir, err := os.MkdirTemp("", "lk")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	cfg := fmt.Sprintf(`{"log":{"level":"error"},"inbounds":[{"type":"mixed","tag":"tun-in","listen":"127.0.0.1","listen_port":%d}],"outbounds":[{"type":"direct","tag":"DIRECT"}],"route":{"final":"DIRECT"}}`, freePort(t))
	old := loadConfig
	t.Cleanup(func() { loadConfig = old })
	loadConfig = func(string) ([]byte, error) { return []byte(cfg), nil }

	c := singbox.New()
	tun, err := startTunnel(dir, c)
	if err != nil {
		t.Fatal(err)
	}
	c.Perf().Sample() // Start took the baseline
	got, err := remote.Dial(filepath.Join(dir, SocketFile)).PerfSamples()
	if err != nil || len(got.Samples) != 1 || got.IntervalSeconds != 10 {
		t.Fatalf("over the socket: %v %+v", err, got)
	}
	tun.Sleep()
	if saved, err := ReadPerfFile(filepath.Join(dir, PerfFile)); err != nil || len(saved.Samples) != 1 {
		t.Fatalf("saved on sleep: %v %+v", err, saved)
	}
	if st, err := os.Stat(filepath.Join(dir, PerfFile)); err != nil || st.Mode().Perm() != 0o600 {
		t.Fatalf("file mode: %v %v", err, st)
	}
	if err := tun.Close(); err != nil {
		t.Fatal(err)
	}

	c2 := singbox.New()
	tun2, err := startTunnel(dir, c2)
	if err != nil {
		t.Fatal(err)
	}
	defer tun2.Close()
	if s, _ := c2.PerfSamples(); len(s.Samples) != 1 || !s.Samples[0].Start {
		t.Fatalf("not loaded: %+v", s)
	}
}
