package singbox

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/compile"
	"github.com/chenhg5/linker/internal/core"
)

// asPhone turns a config compiled for a phone into one a test can run
// without root: the TUN inbound becomes a mixed inbound with the same tag
// on port, so the rules, DNS and trackers are the phone's.
func asPhone(t *testing.T, b []byte, port int) []byte {
	t.Helper()
	var cfg map[string]any
	if err := json.Unmarshal(b, &cfg); err != nil {
		t.Fatal(err)
	}
	if exp, _ := cfg["experimental"].(map[string]any); exp["clash_api"] != nil {
		t.Fatalf("a phone config has the stats API:\n%s", b)
	}
	var ins []any
	for _, in := range cfg["inbounds"].([]any) {
		m := in.(map[string]any)
		if m["type"] == "tun" {
			in = map[string]any{"type": "mixed", "tag": m["tag"], "listen": "127.0.0.1", "listen_port": port}
		}
		ins = append(ins, in)
	}
	cfg["inbounds"] = ins
	out, _ := json.Marshal(cfg)
	return out
}

// TestConnectionFailuresAndDirectIP: a failed dial and a failed TLS
// handshake are recorded on the connection as a reason code and the node,
// with no address or secret; a direct connection to a name gets the
// address it reached; QueryDNS works in process. On a desktop config and
// on iOS and Android ones (which have no stats API).
func TestConnectionFailuresAndDirectIP(t *testing.T) {
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "direct ok")
	}))
	defer backend.Close()
	tlsSrv := httptest.NewTLSServer(http.NotFoundHandler()) // a certificate nobody trusts
	defer tlsSrv.Close()
	backendPort := mustPort(t, backend.URL)
	tlsPort := mustPort(t, tlsSrv.URL)
	dead := freePort(t) // nothing listens: the dial is refused

	for _, platform := range []string{"", compile.PlatformIOS, compile.PlatformAndroid} {
		name := platform
		if name == "" {
			name = "desktop"
		}
		t.Run(name, func(t *testing.T) {
			mixed := freePort(t)
			y := fmt.Sprintf(`
mode: rule
listen: 127.0.0.1:%d
dns:
  remote: []
  direct: [system]
  hosts:
    backend.test: 127.0.0.1
proxies:
  - {name: Dead SS, type: shadowsocks, server: 127.0.0.1, port: %d, method: aes-128-gcm, password: very-secret-pw}
  - {uri: "trojan://very-secret-pw@127.0.0.1:%d?sni=tls.example#Bad%%20TLS"}
groups:
  - {name: Proxy, type: select, proxies: [Dead SS, Bad TLS]}
rules:
  - DOMAIN,refused.test,Dead SS
  - DOMAIN,tls.test,Bad TLS
  - MATCH,DIRECT
`, mixed, dead, tlsPort)
			opt := compile.Options{Platform: platform}
			if platform != "" {
				opt.CacheFile = filepath.Join(t.TempDir(), "cache.db")
			}
			cfg := compileProfile(t, y, opt)
			if platform != "" {
				cfg = asPhone(t, cfg, mixed)
			}
			c := New()
			if err := c.Start(cfg); err != nil {
				t.Fatalf("start: %v\n%s", err, cfg)
			}
			defer c.Stop()

			// The inbound still answers a failure as before.
			for _, h := range []string{"refused.test", "tls.test"} {
				if _, err := get(t, mixed, "http://"+h+"/"); err == nil || !strings.Contains(err.Error(), "502") {
					t.Errorf("%s: want a 502, got %v", h, err)
				}
			}
			// Normal traffic is unaffected.
			if body, err := get(t, mixed, fmt.Sprintf("http://backend.test:%d/", backendPort)); err != nil || body != "direct ok" {
				t.Fatalf("direct: %q %v", body, err)
			}

			for _, tc := range []struct{ host, code, node string }{
				{"refused.test", core.ReasonConnRefused, "Dead SS"},
				{"tls.test", core.ReasonConnTLS, "Bad TLS"},
			} {
				conn := waitConn(t, c, tc.host, func(x core.Connection) bool { return x.ErrorCode != "" })
				if conn.ErrorCode != tc.code || conn.Error != core.ConnFailureText(tc.node, tc.code) {
					t.Errorf("%s: error %q (%s), want %s from %s", tc.host, conn.Error, conn.ErrorCode, tc.code, tc.node)
				}
				for _, secret := range []string{"127.0.0.1", strconv.Itoa(dead), strconv.Itoa(tlsPort), "very-secret-pw", "tls.example"} {
					if strings.Contains(conn.Error, secret) {
						t.Errorf("%s: the error %q shows %q", tc.host, conn.Error, secret)
					}
				}
			}
			ok := waitConn(t, c, "backend.test", func(x core.Connection) bool { return x.DestIP != "" })
			if ok.DestIP != "127.0.0.1" || ok.Error != "" || ok.ErrorCode != "" {
				t.Errorf("direct: dest %q, error %q (%s)", ok.DestIP, ok.Error, ok.ErrorCode)
			}

			// DNS in process: no stats API on phones.
			if got := answers(t, c, "backend.test", "A"); len(got) != 1 || got[0] != "127.0.0.1" {
				t.Errorf("QueryDNS backend.test: %v", got)
			}
			if got := answers(t, c, "backend.test", ""); len(got) != 1 || got[0] != "127.0.0.1" {
				t.Errorf("QueryDNS default type: %v", got)
			}
			if _, err := c.QueryDNS(context.Background(), "backend.test", "NOPE"); err == nil {
				t.Error("an unknown query type was accepted")
			}
		})
	}
}

func TestQueryDNSNotRunning(t *testing.T) {
	if _, err := New().QueryDNS(context.Background(), "example.com", "A"); !errors.Is(err, core.ErrNotRunning) {
		t.Fatalf("got %v", err)
	}
}

func TestConnReason(t *testing.T) {
	for _, tc := range []struct {
		err  error
		want string
	}{
		{&net.OpError{Op: "dial", Err: syscall.ECONNREFUSED}, core.ReasonConnRefused},
		{&net.DNSError{Err: "no such host", Name: "x.test", IsNotFound: true}, core.ReasonConnDNS},
		{context.DeadlineExceeded, core.ReasonConnTimeout},
		{fmt.Errorf("dial: %w", syscall.EHOSTUNREACH), core.ReasonConnUnreachable},
		{io.EOF, core.ReasonConnClosed},
		{errors.New("tls: handshake failure"), core.ReasonConnTLS},
		{errors.New("i/o timeout"), core.ReasonConnTimeout},
		{errors.New("something else"), core.ReasonConnFailed},
	} {
		if got := connReason(tc.err); got != tc.want {
			t.Errorf("%v: %s, want %s", tc.err, got, tc.want)
		}
	}
}

func TestConnNotesLimit(t *testing.T) {
	n := newConnNotes()
	var first, last [16]byte
	for i := 0; i < notesLimit+10; i++ {
		var id [16]byte
		id[0], id[1], id[2] = byte(i), byte(i>>8), byte(i>>16)
		n.update(id, func(v *connNote) { v.reason = core.ReasonConnFailed })
		if i == 0 {
			first = id
		}
		last = id
	}
	if _, ok := n.get(first); ok {
		t.Error("the oldest note was kept")
	}
	if _, ok := n.get(last); !ok || len(n.m) != notesLimit || len(n.order) != notesLimit {
		t.Errorf("kept %d / %d notes", len(n.m), len(n.order))
	}
}

func mustPort(t *testing.T, raw string) int {
	t.Helper()
	u, err := url.Parse(raw)
	if err != nil {
		t.Fatal(err)
	}
	p, _ := strconv.Atoi(u.Port())
	return p
}

// waitConn finds host's connection, open or closed, once done says it is
// complete.
func waitConn(t *testing.T, c *Core, host string, done func(core.Connection) bool) core.Connection {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	var last core.Connection
	for {
		open, err := c.Connections()
		if err != nil {
			t.Fatal(err)
		}
		closed, _, err := c.ClosedConnections(0)
		if err != nil {
			t.Fatal(err)
		}
		for _, x := range append(open, closed...) {
			if x.Host == host {
				last = x
				if done(x) {
					return x
				}
			}
		}
		if time.Now().After(deadline) {
			t.Fatalf("%s: no complete connection; last %+v", host, last)
		}
		time.Sleep(50 * time.Millisecond)
	}
}
