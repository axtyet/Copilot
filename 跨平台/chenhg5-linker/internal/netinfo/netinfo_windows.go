package netinfo

import (
	"context"
	"net/netip"
	"os/exec"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
)

func hide(cmd *exec.Cmd) { cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true} }

const (
	ifTypeEthernet = 6
	ifTypeWiFi     = 71
)

// current picks the connected adapter with a default gateway and the
// lowest IPv4 metric.
func current(ctx context.Context) (Snapshot, error) {
	size := uint32(16 << 10)
	var buf []byte
	for range 3 {
		buf = make([]byte, size)
		err := windows.GetAdaptersAddresses(windows.AF_UNSPEC, windows.GAA_FLAG_INCLUDE_GATEWAYS|windows.GAA_FLAG_SKIP_ANYCAST|windows.GAA_FLAG_SKIP_MULTICAST|windows.GAA_FLAG_SKIP_DNS_SERVER,
			0, (*windows.IpAdapterAddresses)(unsafe.Pointer(&buf[0])), &size)
		if err == windows.ERROR_BUFFER_OVERFLOW {
			continue
		}
		if err != nil {
			return Snapshot{}, err
		}
		break
	}
	var best *windows.IpAdapterAddresses
	var bestGW netip.Addr
	for a := (*windows.IpAdapterAddresses)(unsafe.Pointer(&buf[0])); a != nil; a = a.Next {
		if a.OperStatus != windows.IfOperStatusUp {
			continue
		}
		var gw netip.Addr
		for g := a.FirstGatewayAddress; g != nil; g = g.Next {
			if ip, ok := netip.AddrFromSlice(g.Address.IP()); ok && ip.Unmap().Is4() {
				gw = ip.Unmap()
				break
			}
		}
		if !gw.IsValid() {
			continue
		}
		// A physical adapter beats a virtual one (enhanced mode's TUN, a
		// VPN), whatever their metrics; then the lowest metric wins.
		phys := a.IfType == ifTypeWiFi || a.IfType == ifTypeEthernet
		bestPhys := best != nil && (best.IfType == ifTypeWiFi || best.IfType == ifTypeEthernet)
		if best == nil || phys && !bestPhys || phys == bestPhys && a.Ipv4Metric < best.Ipv4Metric {
			best, bestGW = a, gw
		}
	}
	if best == nil {
		return Snapshot{}, nil
	}
	s := Snapshot{Interface: windows.UTF16PtrToString(best.FriendlyName), Gateway: bestGW}
	switch best.IfType {
	case ifTypeWiFi:
		s.Type = TypeWiFi
	case ifTypeEthernet:
		s.Type = TypeEthernet
	default:
		s.Type = TypeOther
	}
	for u := best.FirstUnicastAddress; u != nil; u = u.Next {
		if ip, ok := netip.AddrFromSlice(u.Address.IP()); ok && !ip.IsLinkLocalUnicast() {
			s.Addrs = append(s.Addrs, netip.PrefixFrom(ip.Unmap(), int(u.OnLinkPrefixLength)))
		}
	}
	if s.Type == TypeWiFi {
		s.SSID, s.SSIDHidden = parseNetshWLAN(run(ctx, "netsh", "wlan", "show", "interfaces"))
	}
	s.RouterMAC = parseArp(run(ctx, "arp", "-a", s.Gateway.String()))
	return s, nil
}
