//go:build !with_mieru

package node

import (
	"strings"
	"testing"
)

// Without mieru in the build, its links and lines are refused at import,
// not imported as lines that never connect.
func TestMieruNotBuilt(t *testing.T) {
	for _, link := range []string{
		"mierus://u:p@example.com?profile=x&port=8964&protocol=TCP",
		"mieru://CgQKAng=",
	} {
		if _, err := ParseURI(link); err == nil || !strings.Contains(err.Error(), "no mieru support") {
			t.Errorf("%s: %v", link, err)
		}
	}
	res, err := ParseSubscription([]byte("proxies:\n  - {name: m, type: mieru, server: example.com, port: 8964, transport: TCP, username: u, password: p}\n  - {name: s, type: socks5, server: example.com, port: 1080}\n"))
	if err != nil {
		t.Fatal(err)
	}
	if len(res.Nodes) != 1 || res.Nodes[0].Name != "s" {
		t.Fatalf("nodes %+v", res.Nodes)
	}
	if _, err := fromSingBox(sbObj{"type": "linker-mieru", "tag": "m", "server": "example.com", "server_port": float64(8964)}, nil, nil); err == nil || !strings.Contains(err.Error(), "no mieru support") {
		t.Errorf("sing-box: %v", err)
	}
}
