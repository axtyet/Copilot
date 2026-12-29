//go:build with_dnstt

package singbox

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/compile"
	"github.com/chenhg5/linker/internal/dnstt/testserver"
	"www.bamsoftware.com/git/dnstt.git/dns"
	"www.bamsoftware.com/git/dnstt.git/noise"
)

// A SOCKS5 line over a DNS tunnel, as a profile gives it: the core sends
// the line's connections as DNS queries to the tunnel's resolver (here the
// tunnel's server itself, on loopback UDP), whose server forwards them to
// the SOCKS5 server. A page loads through it, on a desktop and on a phone.
func TestDNSTTLine(t *testing.T) {
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, strings.Repeat("hello ", 2000))
	}))
	defer backend.Close()

	// The SOCKS5 server the tunnel forwards to.
	socksPort := freePort(t)
	server := New()
	scfg, _ := json.Marshal(map[string]any{"log": map[string]any{"level": "error"}, "outbounds": []any{map[string]any{"type": "direct"}},
		"inbounds": []any{map[string]any{"type": "socks", "listen": "127.0.0.1", "listen_port": socksPort,
			"users": []any{map[string]any{"username": "u", "password": "p"}}}}})
	if err := server.Start(scfg); err != nil {
		t.Fatal(err)
	}
	defer server.Stop()

	// The tunnel's server.
	priv, err := noise.GeneratePrivkey()
	if err != nil {
		t.Fatal(err)
	}
	udp, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer udp.Close()
	domain, _ := dns.ParseName("t.example.com")
	go testserver.Run(priv, domain, fmt.Sprintf("127.0.0.1:%d", socksPort), udp)
	pub := hex.EncodeToString(noise.PubkeyFromPrivkey(priv))

	for _, platform := range []string{"", compile.PlatformAndroid} {
		t.Run("platform="+platform, func(t *testing.T) {
			y := fmt.Sprintf(`mode: rule
dns: {remote: [], direct: [system]}
proxies:
  - {name: L, type: socks, server: 127.0.0.1, port: %d, username: u, password: p,
     dnstt: {domain: t.example.com, public_key: %s, resolver: "udp://%s"}}
groups:
  - {name: Proxy, type: select, proxies: [L]}
rules:
  - MATCH,Proxy
`, socksPort, pub, udp.LocalAddr())
			cfg := compileProfile(t, y, compile.Options{Platform: platform})
			var m map[string]any
			if err := json.Unmarshal(cfg, &m); err != nil {
				t.Fatal(err)
			}
			delete(m, "inbounds") // a phone's TUN cannot open here
			cfg, _ = json.Marshal(m)
			c := New()
			if err := c.Start(cfg); err != nil {
				t.Fatalf("start: %v\n%s", err, cfg)
			}
			defer c.Stop()
			d, err := c.Test(context.Background(), []string{"L"}, backend.URL, 30*time.Second)
			if err != nil {
				t.Fatal(err)
			}
			if d[0].Error != "" {
				t.Fatalf("speed test: %+v", d[0])
			}
		})
	}
}

// The wrong key: the handshake fails, and the line reports it.
func TestDNSTTWrongKey(t *testing.T) {
	priv, _ := noise.GeneratePrivkey()
	other, _ := noise.GeneratePrivkey()
	udp, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer udp.Close()
	domain, _ := dns.ParseName("t.example.com")
	go testserver.Run(priv, domain, "127.0.0.1:9", udp)
	y := fmt.Sprintf(`mode: rule
dns: {remote: [], direct: [system]}
proxies:
  - {name: L, type: socks, server: 127.0.0.1, port: 1080,
     dnstt: {domain: t.example.com, public_key: %s, resolver: "%s"}}
groups:
  - {name: Proxy, type: select, proxies: [L]}
rules:
  - MATCH,Proxy
`, hex.EncodeToString(noise.PubkeyFromPrivkey(other)), udp.LocalAddr())
	cfg := compileProfile(t, y, compile.Options{})
	c := New()
	if err := c.Start(cfg); err != nil {
		t.Fatalf("start: %v", err)
	}
	defer c.Stop()
	d, err := c.Test(context.Background(), []string{"L"}, "http://127.0.0.1:9/", 5*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	if d[0].Error == "" {
		t.Fatal("a line with the wrong key worked")
	}
}
