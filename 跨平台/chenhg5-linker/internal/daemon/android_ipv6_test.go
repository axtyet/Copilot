package daemon

import (
	"encoding/json"
	"net/netip"
	"os"
	"path/filepath"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/netinfo"
)

// tunHasIPv6 reports whether the TUN inbound of cfg has an IPv6 address,
// and whether its fake IPs have an IPv6 range.
func tunHasIPv6(t *testing.T, cfg string) (addr, fake bool) {
	t.Helper()
	var c struct {
		Inbounds []struct {
			Type    string   `json:"type"`
			Address []string `json:"address"`
		} `json:"inbounds"`
		DNS struct {
			Servers []map[string]any `json:"servers"`
		} `json:"dns"`
	}
	if err := json.Unmarshal([]byte(cfg), &c); err != nil {
		t.Fatal(err)
	}
	tun := false
	for _, in := range c.Inbounds {
		if in.Type != "tun" {
			continue
		}
		tun = true
		for _, a := range in.Address {
			if netip.MustParsePrefix(a).Addr().Is6() {
				addr = true
			}
		}
	}
	if !tun {
		t.Fatalf("no TUN inbound:\n%s", cfg)
	}
	for _, s := range c.DNS.Servers {
		if s["type"] == "fakeip" && s["inet6_range"] != nil {
			fake = true
		}
	}
	return addr, fake
}

// #520: on Android, the VPN has an IPv6 address only while the phone's
// network has IPv6. With one on a network without IPv6, apps connect to
// IPv6 addresses that DIRECT cannot reach, and do not fall back to IPv4.
func TestAndroidVPNFollowsNetworkIPv6(t *testing.T) {
	home := t.TempDir()
	if err := os.WriteFile(filepath.Join(home, "profile.yaml"), []byte(policyProfile), 0o600); err != nil {
		t.Fatal(err)
	}
	c := &liveCore{}
	s, err := New(Config{Home: home, Core: c, Platform: PlatformAndroid})
	if err != nil {
		t.Fatal(err)
	}
	// Started before the network is known: IPv6 as before.
	if _, err := s.Start(api.StartRequest{}); err != nil {
		t.Fatal(err)
	}
	if a, f := tunHasIPv6(t, c.cfgs[len(c.cfgs)-1]); !a || !f {
		t.Fatalf("unknown network: IPv6 address %v, fake range %v", a, f)
	}

	// Wi-Fi with IPv4 only (a ULA is not the internet): the VPN goes
	// without IPv6.
	v4wifi := netinfo.Snapshot{Interface: "wlan0", Type: netinfo.TypeWiFi, Gateway: netip.MustParseAddr("192.168.1.1"),
		Addrs: []netip.Prefix{netip.MustParsePrefix("192.168.1.23/24"), netip.MustParsePrefix("fd00::23/64")}}
	starts := c.starts
	s.setNetwork(v4wifi)
	if c.starts != starts+1 {
		t.Fatalf("no IPv6: %d reloads", c.starts-starts)
	}
	if a, f := tunHasIPv6(t, c.cfgs[len(c.cfgs)-1]); a || f {
		t.Fatalf("no IPv6: IPv6 address %v, fake range %v", a, f)
	}

	// A new IPv4 address on the same network: nothing to rebuild.
	moved := v4wifi
	moved.Addrs = []netip.Prefix{netip.MustParsePrefix("192.168.1.24/24")}
	s.setNetwork(moved)
	if c.starts != starts+1 {
		t.Fatal("rebuilt the VPN for a new IPv4 address")
	}

	// Mobile data with IPv6 (464XLAT): IPv6 is back.
	cell := netinfo.Snapshot{Interface: "rmnet_data0", Type: netinfo.TypeOther,
		Addrs: []netip.Prefix{netip.MustParsePrefix("2409:8900:1:2::5/64")}}
	s.setNetwork(cell)
	if c.starts != starts+2 {
		t.Fatalf("IPv6 network: %d reloads", c.starts-starts)
	}
	if a, f := tunHasIPv6(t, c.cfgs[len(c.cfgs)-1]); !a || !f {
		t.Fatalf("IPv6 network: IPv6 address %v, fake range %v", a, f)
	}
	// Its privacy address rotating changes nothing.
	rotated := cell
	rotated.Addrs = []netip.Prefix{netip.MustParsePrefix("2409:8900:1:2::6/64")}
	s.setNetwork(rotated)
	if c.starts != starts+2 {
		t.Fatal("rebuilt the VPN for a new IPv6 address")
	}
}

// Only Android: iOS keeps its tunnel as it is.
func TestIOSVPNKeepsIPv6(t *testing.T) {
	home := t.TempDir()
	if err := os.WriteFile(filepath.Join(home, "profile.yaml"), []byte(policyProfile), 0o600); err != nil {
		t.Fatal(err)
	}
	c := &liveCore{}
	s, err := New(Config{Home: home, Core: c, Platform: PlatformIOS})
	if err != nil {
		t.Fatal(err)
	}
	s.setNetwork(netinfo.Snapshot{Interface: "en0", Type: netinfo.TypeWiFi, Addrs: []netip.Prefix{netip.MustParsePrefix("192.168.1.23/24")}})
	if _, err := s.Start(api.StartRequest{}); err != nil {
		t.Fatal(err)
	}
	if a, _ := tunHasIPv6(t, c.cfgs[len(c.cfgs)-1]); !a {
		t.Fatal("iOS tunnel without IPv6")
	}
}
