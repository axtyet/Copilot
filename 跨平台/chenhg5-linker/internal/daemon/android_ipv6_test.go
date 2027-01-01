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

// A phone's config always gives the VPN an IPv6 address, whatever network
// the phone is on, and a network without IPv6 reloads nothing: the VPN
// leaves IPv6 out itself (mobile/linkerkit), as this daemon does not run
// while the phone's app is suspended (#520, #624).
func TestPhoneConfigKeepsIPv6(t *testing.T) {
	for _, platform := range []string{PlatformAndroid, PlatformIOS} {
		home := t.TempDir()
		if err := os.WriteFile(filepath.Join(home, "profile.yaml"), []byte(policyProfile), 0o600); err != nil {
			t.Fatal(err)
		}
		c := &liveCore{}
		s, err := New(Config{Home: home, Core: c, Platform: platform})
		if err != nil {
			t.Fatal(err)
		}
		v4wifi := netinfo.Snapshot{Interface: "wlan0", Type: netinfo.TypeWiFi, Gateway: netip.MustParseAddr("192.168.1.1"),
			Addrs: []netip.Prefix{netip.MustParsePrefix("192.168.1.23/24")}}
		s.setNetwork(v4wifi)
		if _, err := s.Start(api.StartRequest{}); err != nil {
			t.Fatal(err)
		}
		if a, f := tunHasIPv6(t, c.cfgs[len(c.cfgs)-1]); !a || !f {
			t.Fatalf("%s: IPv6 address %v, fake range %v", platform, a, f)
		}
		starts := c.starts
		s.setNetwork(netinfo.Snapshot{Interface: "rmnet_data0", Type: netinfo.TypeOther,
			Addrs: []netip.Prefix{netip.MustParsePrefix("2409:8900:1:2::5/64")}})
		s.setNetwork(v4wifi)
		if c.starts != starts {
			t.Fatalf("%s: %d reloads", platform, c.starts-starts)
		}
	}
}
