//go:build !darwin && !windows

package netinfo

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

func hide(*exec.Cmd) {}

// current reads Linux's /proc and /sys; other systems report offline.
func current(ctx context.Context) (Snapshot, error) {
	b, err := os.ReadFile("/proc/net/route")
	if err != nil {
		return Snapshot{}, nil
	}
	var s Snapshot
	s.Interface, s.Gateway = parseProcRoute(string(b))
	if s.Interface == "" {
		return Snapshot{}, nil
	}
	dir := filepath.Join("/sys/class/net", s.Interface)
	switch t, _ := os.ReadFile(filepath.Join(dir, "type")); {
	case exists(filepath.Join(dir, "wireless")):
		s.Type = TypeWiFi
		s.SSID = run(ctx, "iwgetid", "-r")
	case strings.TrimSpace(string(t)) == "1":
		s.Type = TypeEthernet
	case len(t) > 0:
		s.Type = TypeOther
	}
	if s.Gateway.IsValid() {
		if a, err := os.ReadFile("/proc/net/arp"); err == nil {
			s.RouterMAC = parseProcArp(string(a), s.Gateway)
		}
	}
	return s, nil
}

func exists(p string) bool {
	_, err := os.Stat(p)
	return err == nil
}
