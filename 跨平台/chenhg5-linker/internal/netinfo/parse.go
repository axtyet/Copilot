package netinfo

import (
	"bufio"
	"encoding/hex"
	"net/netip"
	"regexp"
	"strings"
)

// The parsers below read the output of OS tools and files. They live here,
// not in the per-OS files, so every platform's tests cover all of them.

// parseRouteGet reads `route -n get default` (macOS): the gateway and the
// interface.
func parseRouteGet(out string) (iface string, gw netip.Addr) {
	sc := bufio.NewScanner(strings.NewReader(out))
	for sc.Scan() {
		k, v, ok := strings.Cut(strings.TrimSpace(sc.Text()), ":")
		if !ok {
			continue
		}
		v = strings.TrimSpace(v)
		switch strings.TrimSpace(k) {
		case "gateway":
			if a, err := netip.ParseAddr(v); err == nil {
				gw = a
			}
		case "interface":
			iface = v
		}
	}
	return iface, gw
}

// parseNetstatDefault finds the first IPv4 default route in `netstat -rn
// -f inet` (macOS) whose interface is not a tunnel: with enhanced mode (or a
// VPN) on, the default route goes through a utun interface, but the network
// the computer is on is the one under it.
func parseNetstatDefault(out string) (iface string, gw netip.Addr) {
	sc := bufio.NewScanner(strings.NewReader(out))
	for sc.Scan() {
		f := strings.Fields(sc.Text())
		if len(f) < 4 || f[0] != "default" {
			continue
		}
		a, err := netip.ParseAddr(f[1])
		if err != nil {
			continue
		}
		name := f[3]
		if strings.HasPrefix(name, "utun") || strings.HasPrefix(name, "ipsec") || strings.HasPrefix(name, "ppp") {
			continue
		}
		return name, a
	}
	return "", netip.Addr{}
}

// parseHardwarePorts reads `networksetup -listallhardwareports` (macOS)
// into interface -> type.
func parseHardwarePorts(out string) map[string]string {
	types := map[string]string{}
	port := ""
	sc := bufio.NewScanner(strings.NewReader(out))
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if v, ok := strings.CutPrefix(line, "Hardware Port:"); ok {
			port = strings.TrimSpace(v)
			continue
		}
		if v, ok := strings.CutPrefix(line, "Device:"); ok && port != "" {
			dev := strings.TrimSpace(v)
			switch {
			case port == "Wi-Fi" || port == "AirPort":
				types[dev] = TypeWiFi
			case strings.Contains(port, "Ethernet") || strings.Contains(port, "LAN") || strings.HasPrefix(port, "Thunderbolt") && !strings.Contains(port, "Bridge"):
				types[dev] = TypeEthernet
			default:
				types[dev] = TypeOther
			}
			port = ""
		}
	}
	return types
}

// parseGetSummary reads `ipconfig getsummary <if>` (macOS) for the Wi-Fi
// name. Without Location permission macOS prints "<redacted>".
func parseGetSummary(out string) (ssid string, hidden bool) {
	sc := bufio.NewScanner(strings.NewReader(out))
	for sc.Scan() {
		k, v, ok := strings.Cut(sc.Text(), " : ")
		if !ok || strings.TrimSpace(k) != "SSID" {
			continue
		}
		v = strings.TrimSpace(v)
		if v == "" || v == "<redacted>" {
			return "", true
		}
		return v, false
	}
	return "", false
}

var macRe = regexp.MustCompile(`(?i)\b([0-9a-f]{1,2}(?:[:-][0-9a-f]{1,2}){5})\b`)

// parseArp finds the MAC in `arp -n <ip>` (macOS: "? (192.168.1.1) at
// 0:11:22:33:44:55 on en0 ...") or `arp -a <ip>` (Windows: "192.168.1.1
// 00-11-22-33-44-55 dynamic"). "(incomplete)" yields "".
func parseArp(out string) string {
	m := macRe.FindStringSubmatch(out)
	if m == nil {
		return ""
	}
	mac, ok := NormalizeMAC(m[1])
	if !ok || mac == "ff:ff:ff:ff:ff:ff" || mac == "00:00:00:00:00:00" {
		return ""
	}
	return mac
}

// parseProcRoute reads /proc/net/route (Linux): the default route's
// interface and gateway, lowest metric first.
func parseProcRoute(out string) (iface string, gw netip.Addr) {
	best := -1
	sc := bufio.NewScanner(strings.NewReader(out))
	for sc.Scan() {
		f := strings.Fields(sc.Text())
		if len(f) < 8 || f[1] != "00000000" || f[7] != "00000000" {
			continue
		}
		metric := 0
		for _, c := range f[6] {
			metric = metric*10 + int(c-'0')
		}
		b, err := hex.DecodeString(f[2])
		if err != nil || len(b) != 4 {
			continue
		}
		if best >= 0 && metric >= best {
			continue
		}
		best = metric
		iface = f[0]
		// /proc/net/route stores the address little-endian.
		gw = netip.AddrFrom4([4]byte{b[3], b[2], b[1], b[0]})
	}
	return iface, gw
}

// parseProcArp finds ip's MAC in /proc/net/arp (Linux).
func parseProcArp(out string, ip netip.Addr) string {
	sc := bufio.NewScanner(strings.NewReader(out))
	for sc.Scan() {
		f := strings.Fields(sc.Text())
		if len(f) >= 4 && f[0] == ip.String() {
			if mac, ok := NormalizeMAC(f[3]); ok && mac != "00:00:00:00:00:00" {
				return mac
			}
		}
	}
	return ""
}

// parseNetshWLAN reads `netsh wlan show interfaces` (Windows) for the
// connected interface's SSID. Field labels are localized, but "SSID" and
// "BSSID" are not; without Location permission (Windows 11 24H2) netsh
// prints no SSID line and mentions location instead.
func parseNetshWLAN(out string) (ssid string, hidden bool) {
	sc := bufio.NewScanner(strings.NewReader(out))
	for sc.Scan() {
		k, v, ok := strings.Cut(sc.Text(), ":")
		if !ok || strings.TrimSpace(k) != "SSID" {
			continue
		}
		if v = strings.TrimSpace(v); v != "" {
			return v, false
		}
	}
	return "", strings.Contains(strings.ToLower(out), "location")
}
