package netinfo

import (
	"context"
	"os/exec"
	"strings"
)

func isTunnel(name string) bool {
	return strings.HasPrefix(name, "utun") || strings.HasPrefix(name, "ipsec") || strings.HasPrefix(name, "ppp")
}

func hide(*exec.Cmd) {}

func current(ctx context.Context) (Snapshot, error) {
	var s Snapshot
	s.Interface, s.Gateway = parseRouteGet(run(ctx, "/sbin/route", "-n", "get", "default"))
	if isTunnel(s.Interface) {
		// Enhanced mode or a VPN: look under the tunnel.
		if i, gw := parseNetstatDefault(run(ctx, "/usr/sbin/netstat", "-rn", "-f", "inet")); i != "" {
			s.Interface, s.Gateway = i, gw
		}
	}
	if s.Interface == "" {
		return Snapshot{}, nil
	}
	if t, ok := parseHardwarePorts(run(ctx, "/usr/sbin/networksetup", "-listallhardwareports"))[s.Interface]; ok {
		s.Type = t
	} else {
		s.Type = TypeOther // a tunnel with nothing under it, a phone hotspot over USB...
	}
	if s.Type == TypeWiFi {
		// Since macOS 14 this shows "<redacted>" unless the caller has
		// Location permission.
		s.SSID, s.SSIDHidden = parseGetSummary(run(ctx, "/usr/sbin/ipconfig", "getsummary", s.Interface))
	}
	if s.Gateway.IsValid() {
		s.RouterMAC = parseArp(run(ctx, "/usr/sbin/arp", "-n", s.Gateway.String()))
	}
	return s, nil
}
