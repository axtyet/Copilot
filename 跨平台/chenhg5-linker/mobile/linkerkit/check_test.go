package linkerkit

import (
	"testing"

	"github.com/chenhg5/linker/internal/compile"
	"github.com/chenhg5/linker/internal/profile"
)

// The app checks each config before the tunnel gets it, with a core that
// has a platform: without one, sing-box opens a netlink socket to watch the
// network, which Android forbids apps (the check failed on every phone).
func TestAppChecksPhoneConfigs(t *testing.T) {
	p, err := profile.Parse([]byte(`
mode: rule
listen: 127.0.0.1:7890
proxies:
  - {name: SS, type: shadowsocks, server: 10.0.2.2, port: 28388, method: aes-128-gcm, password: test}
groups:
  - {name: Proxy, type: select, proxies: [SS, DIRECT]}
rules:
  - PROCESS-NAME,org.telegram.messenger,Proxy
  - IP-CIDR,203.0.113.0/24,Proxy
  - MATCH,DIRECT
android: {per_app: exclude, apps: [com.android.chrome]}
`))
	if err != nil {
		t.Fatal(err)
	}
	r, err := p.Resolve(nil)
	if err != nil {
		t.Fatal(err)
	}
	v := newVPNCore(t.TempDir(), nil)
	for _, platform := range []string{compile.PlatformAndroid, compile.PlatformIOS} {
		res, err := compile.SingBox(r, compile.Options{Platform: platform})
		if err != nil {
			t.Fatal(err)
		}
		if err := v.Check(res.JSON()); err != nil {
			t.Fatalf("%s: %v", platform, err)
		}
	}
}
