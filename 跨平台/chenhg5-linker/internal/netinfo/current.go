package netinfo

import (
	"context"
	"net"
	"net/netip"
	"os/exec"
	"strings"
	"time"
)

// Current reads the network this computer is on now. It runs a few quick
// OS tools (macOS: route, networksetup, ipconfig, arp); call it when the
// network may have changed, not in a tight loop. What cannot be read is
// left empty; only a missing default route makes the Snapshot offline.
func Current(ctx context.Context) (Snapshot, error) {
	s, err := current(ctx)
	if err != nil {
		return Snapshot{}, err
	}
	if s.Interface != "" && len(s.Addrs) == 0 {
		s.Addrs = addrsOf(s.Interface)
	}
	// On Wi-Fi without a name: the OS keeps it from us.
	if s.Type == TypeWiFi && s.SSID == "" {
		s.SSIDHidden = true
	}
	return s, nil
}

// addrsOf lists an interface's addresses with their prefix.
func addrsOf(name string) []netip.Prefix {
	ifc, err := net.InterfaceByName(name)
	if err != nil {
		return nil
	}
	as, err := ifc.Addrs()
	if err != nil {
		return nil
	}
	var out []netip.Prefix
	for _, a := range as {
		n, ok := a.(*net.IPNet)
		if !ok {
			continue
		}
		ip, ok := netip.AddrFromSlice(n.IP)
		if !ok || ip.IsLinkLocalUnicast() {
			continue
		}
		ones, _ := n.Mask.Size()
		out = append(out, netip.PrefixFrom(ip.Unmap(), ones))
	}
	return out
}

// run runs a tool briefly and returns its output ("" on failure).
func run(ctx context.Context, name string, args ...string) string {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, name, args...)
	hide(cmd)
	b, err := cmd.Output()
	if err != nil && len(b) == 0 {
		return ""
	}
	return strings.TrimSpace(string(b))
}
