package node

import (
	"strings"
	"testing"
)

// mihomo behaviours a Clash import must keep for lines to connect.
func TestClashLikeMihomo(t *testing.T) {
	body := []byte(`
global-client-fingerprint: firefox
proxies:
  - {name: cdn-vmess, type: vmess, server: 104.16.1.1, port: 443, uuid: 26b8f1a0-1c6e-4c58-9b4c-3f4c1b2a8d11, alterId: 0, cipher: auto, tls: true, network: ws, ws-opts: {path: /ray, headers: {Host: real.example.com}}}
  - {name: cdn-vless, type: vless, server: cdn.example.net, port: 443, uuid: 26b8f1a0-1c6e-4c58-9b4c-3f4c1b2a8d11, tls: true, network: ws, ws-opts: {path: /ws, headers: {host: v.example.com}}}
  - {name: named, type: vmess, server: 104.16.1.1, port: 443, uuid: 26b8f1a0-1c6e-4c58-9b4c-3f4c1b2a8d11, alterId: 0, cipher: auto, tls: true, servername: sni.example.com, client-fingerprint: safari, network: ws, ws-opts: {headers: {Host: real.example.com}}}
  - {name: trojan-ws, type: trojan, server: t.example.com, port: 443, password: x, network: ws, ws-opts: {headers: {Host: other.example.com}}}
  - {name: reality, type: vless, server: 1.2.3.4, port: 443, uuid: 26b8f1a0-1c6e-4c58-9b4c-3f4c1b2a8d11, tls: true, servername: www.example.com, flow: xtls-rprx-vision, reality-opts: {public-key: fGkM6pPd8wQkTQ5aWdmDkZ6tJ8XvUk0mVxw2bqS8xH0, short-id: ab12}}
  - {name: ss, type: ss, server: s.example.com, port: 8388, cipher: aes-128-gcm, password: x}
`)
	c, err := ParseClash(body)
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]*Node{}
	for _, p := range c.Proxies {
		n, err := FromClash(p)
		if err != nil {
			t.Fatalf("%v: %v", p["name"], err)
		}
		got[n.Name] = n
	}
	for name, want := range map[string][2]string{
		// The ws Host header is the TLS server name when servername is not set.
		"cdn-vmess": {"real.example.com", "firefox"},
		"cdn-vless": {"v.example.com", "firefox"},
		// A line's own settings win.
		"named": {"sni.example.com", "safari"},
		// mihomo's trojan does not take the Host header for SNI.
		"trojan-ws": {"", "firefox"},
		// The global fingerprint, not the REALITY default (chrome).
		"reality": {"www.example.com", "firefox"},
	} {
		n := got[name]
		if n.TLS == nil || n.TLS.SNI != want[0] || n.TLS.Fingerprint != want[1] {
			t.Errorf("%s: tls %+v, want sni %q fingerprint %q", name, n.TLS, want[0], want[1])
		}
	}
	enc := ClashProxy{"name": "enc", "type": "vless", "server": "e.example.com", "port": 443, "uuid": "26b8f1a0-1c6e-4c58-9b4c-3f4c1b2a8d11", "encryption": "mlkem768x25519plus.native.0rtt.secretkey"}
	if _, err := FromClash(enc); err == nil {
		t.Error("a line with VLESS encryption was imported")
	} else if strings.Contains(err.Error(), "secretkey") {
		t.Errorf("the error shows the key: %v", err)
	}
	enc["encryption"] = "none"
	if _, err := FromClash(enc); err != nil {
		t.Errorf("encryption none: %v", err)
	}
	if got["ss"].TLS != nil {
		t.Errorf("ss got tls: %+v", got["ss"].TLS)
	}
}
