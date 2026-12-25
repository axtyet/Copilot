package profile

import (
	"fmt"
	"net/netip"
	"strings"

	"github.com/chenhg5/linker/internal/netinfo"
)

// SubnetMatcher parses current-network expressions; it never matches the
// destination or a LAN client's source address. Detection belongs to netinfo.
func SubnetMatcher(value string) (netinfo.Matcher, error) {
	if p, err := netip.ParsePrefix(value); err == nil {
		return netinfo.Matcher{CIDR: []netip.Prefix{p.Masked()}}, nil
	}
	kind, v, prefixed := strings.Cut(value, ":")
	if !prefixed || v == "" {
		return netinfo.Matcher{}, fmt.Errorf("SUBNET expects a CIDR, SSID:name, ROUTER:gateway-IP or TYPE:WIFI/WIRED")
	}
	switch strings.ToUpper(kind) {
	case "SSID":
		return netinfo.Matcher{SSID: []string{v}}, nil
	case "ROUTER":
		ip, err := netip.ParseAddr(v)
		if err != nil {
			return netinfo.Matcher{}, fmt.Errorf("SUBNET ROUTER expects a gateway IP, not a MAC address")
		}
		return netinfo.Matcher{Gateway: []netip.Addr{ip}}, nil
	case "TYPE":
		var typ string
		switch strings.ToUpper(v) {
		case "WIFI":
			typ = netinfo.TypeWiFi
		case "WIRED", "ETHERNET":
			typ = netinfo.TypeEthernet
		case "OTHER":
			typ = netinfo.TypeOther
		default:
			return netinfo.Matcher{}, fmt.Errorf("SUBNET TYPE must be WIFI, WIRED or OTHER")
		}
		return netinfo.Matcher{Type: []string{typ}}, nil
	}
	return netinfo.Matcher{}, fmt.Errorf("unsupported SUBNET expression; use CIDR, SSID:, ROUTER: or TYPE:")
}

// EvalSubnet preserves missing network information, including a hidden Wi-Fi
// name and unavailable interface addresses, as unknown rather than false.
func EvalSubnet(value string, snapshot *netinfo.Snapshot) (netinfo.Result, string) {
	if snapshot == nil {
		return netinfo.Unknown, "current network is unknown (offline explanation has no network snapshot)"
	}
	m, err := SubnetMatcher(value)
	if err != nil {
		return netinfo.Unknown, err.Error()
	}
	if len(m.CIDR) > 0 && snapshot.Online() && len(snapshot.Addrs) == 0 {
		return netinfo.Unknown, "current interface addresses are unavailable"
	}
	result := m.Eval(*snapshot)
	if result == netinfo.Unknown {
		switch {
		case len(m.SSID) > 0:
			return result, "Wi-Fi name is hidden or unavailable; grant Location permission or match ROUTER instead"
		case len(m.Gateway) > 0:
			return result, "current default gateway is unavailable"
		default:
			return result, "current network type is unavailable"
		}
	}
	return result, "current outgoing network"
}
