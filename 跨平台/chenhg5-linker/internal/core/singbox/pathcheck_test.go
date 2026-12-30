package singbox

import (
	"context"
	"crypto/tls"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/core"
)

// A path check past Linker looks the name up on the direct DNS server and
// dials on DIRECT; through Linker the rules choose the outbound (here
// LINE, by the test server's address) and the TLS handshake completes.
// Neither shows in the connection list or the usage.
func TestCheckPath(t *testing.T) {
	srv := httptest.NewTLSServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}))
	defer srv.Close()
	pool := srv.Client().Transport.(*http.Transport).TLSClientConfig.RootCAs
	addr := strings.TrimPrefix(srv.URL, "https://")

	c := New()
	cfg := fmt.Sprintf(`{"log":{"level":"error"},
"dns":{"servers":[{"type":"hosts","tag":"dns-direct","predefined":{"example.com":["127.0.0.1"]}}]},
"inbounds":[{"type":"mixed","tag":"mixed-in","listen":"127.0.0.1","listen_port":%d}],
"outbounds":[{"type":"direct","tag":"DIRECT"},{"type":"direct","tag":"LINE"}],
"route":{"rules":[{"ip_cidr":["127.0.0.1/32"],"outbound":"LINE"}],"final":"DIRECT"}}`, freePort(t))
	if err := c.Start([]byte(cfg)); err != nil {
		t.Fatal(err)
	}
	defer c.Stop()
	c.probeTest = &probeHook{
		dialAddr: func(a string) string {
			if strings.HasSuffix(a, ":443") && !strings.HasPrefix(a, "203.0.113.") {
				return addr
			}
			return "127.0.0.1:1" // refused
		},
		tls: &tls.Config{RootCAs: pool},
	}
	ctx := context.Background()

	past, err := c.CheckPath(ctx, core.PathCheck{Addr: "example.com:443", TLS: true})
	if err != nil || past.Error != "" || past.DNSMS == 0 || past.ConnectMS == 0 || past.TLSMS == 0 || past.TotalMS < past.ConnectMS || past.Outbound != "" {
		t.Fatalf("past: %v %+v", err, past)
	}
	// A plain TCP connect to a public address; one that refuses says so.
	if p, _ := c.CheckPath(ctx, core.PathCheck{Addr: "1.1.1.1:443"}); p.Error != "" || p.DNSMS != 0 || p.TLSMS != 0 || p.ConnectMS == 0 {
		t.Fatalf("tcp: %+v", p)
	}
	if p, _ := c.CheckPath(ctx, core.PathCheck{Addr: "203.0.113.9:443", TimeoutMS: 2000}); !strings.HasPrefix(p.Error, "connect: ") {
		t.Fatalf("refused: %+v", p)
	}

	through, err := c.CheckPath(ctx, core.PathCheck{Addr: "example.com:443", Through: true})
	if err != nil || through.Error != "" || through.Outbound != "LINE" || through.TotalMS == 0 {
		t.Fatalf("through: %v %+v", err, through)
	}
	time.Sleep(50 * time.Millisecond)
	if n, _ := c.ConnectionCount(); n != 0 {
		t.Fatalf("connections listed: %d", n)
	}
	if up, down, _ := c.Totals(); up != 0 || down != 0 {
		t.Fatalf("usage counted: %d %d", up, down)
	}

	// Only public destinations on 443.
	for _, bad := range []core.PathCheck{{Addr: "example.com:80"}, {Addr: "192.168.1.1:443"}, {Addr: "router.lan:443"}, {Addr: "1.1.1.1:443", Through: true}, {Addr: "198.18.0.5:443"}} {
		if _, err := c.CheckPath(ctx, bad); err == nil {
			t.Errorf("%+v accepted", bad)
		}
	}
	c.Stop()
	if _, err := c.CheckPath(ctx, core.PathCheck{Addr: "example.com:443"}); err == nil {
		t.Fatal("a stopped core checked a path")
	}
}

// The core samples its process while a box runs.
func TestCorePerfSamples(t *testing.T) {
	c := New()
	if s, _ := c.PerfSamples(); len(s.Samples) != 0 || s.IntervalSeconds != 10 {
		t.Fatalf("%+v", s)
	}
	cfg := fmt.Sprintf(`{"log":{"level":"error"},"inbounds":[{"type":"mixed","listen":"127.0.0.1","listen_port":%d}],"outbounds":[{"type":"direct","tag":"DIRECT"}]}`, freePort(t))
	if err := c.Start([]byte(cfg)); err != nil {
		t.Fatal(err)
	}
	defer c.Stop()
	c.Perf().Sample() // Start took the baseline
	s, _ := c.PerfSamples()
	if len(s.Samples) != 1 || !s.Samples[0].Start || s.Samples[0].Used == 0 || s.Samples[0].Goroutines == 0 {
		t.Fatalf("%+v", s)
	}
}

// Linker's own DNS servers time their lookups for the samples, when the
// core gave them a timer (core.WithDNSTimer).
func TestDNSFallbackTimed(t *testing.T) {
	timer := &core.DNSTimer{}
	rec := core.NewPerfRecorder(core.PerfSource{DNS: timer})
	f := fallbackFor(t, newFakeDNS("a", "192.0.2.1", 30*time.Millisecond), newFakeDNS("b", "192.0.2.2", time.Second))
	f.ctx = core.WithDNSTimer(context.Background(), timer)
	rec.Sample() // baseline
	lookup(t, f)
	rec.Sample()
	s := rec.Samples().Samples
	if len(s) != 1 || s[0].DNSLookups != 1 || s[0].DNSMS == nil || *s[0].DNSMS < 30 {
		t.Fatalf("%+v", s)
	}
}

// With a direct DNS server that does not answer, a site's name fails past
// Linker (at "dns:") and through it, and a fresh lookup fails as a failure,
// not as an NXDOMAIN answer.
func TestCheckPathDeadDNS(t *testing.T) {
	dead := freePort(t) // nothing listens there
	c := New()
	cfg := fmt.Sprintf(`{"log":{"level":"error"},
"dns":{"servers":[{"type":"udp","tag":"dns-direct","server":"127.0.0.1","server_port":%d}],"final":"dns-direct"},
"inbounds":[{"type":"mixed","tag":"mixed-in","listen":"127.0.0.1","listen_port":%d}],
"outbounds":[{"type":"direct","tag":"DIRECT"}],
"route":{"final":"DIRECT","default_domain_resolver":"dns-direct"}}`, dead, freePort(t))
	if err := c.Start([]byte(cfg)); err != nil {
		t.Fatal(err)
	}
	defer c.Stop()
	ctx := context.Background()
	past, err := c.CheckPath(ctx, core.PathCheck{Addr: "example.com:443", TLS: true, TimeoutMS: 3000})
	if err != nil || !strings.HasPrefix(past.Error, "dns: ") || past.ConnectMS != 0 {
		t.Fatalf("past: %v %+v", err, past)
	}
	through, err := c.CheckPath(ctx, core.PathCheck{Addr: "example.com:443", Through: true, TimeoutMS: 3000})
	if err != nil || through.Error == "" {
		t.Fatalf("through: %v %+v", err, through)
	}
	_, err = c.LookupDirect(ctx, "linker-0123456789ab.example.com")
	if err == nil || strings.Contains(err.Error(), "NXDOMAIN") {
		t.Fatalf("fresh lookup: %v", err)
	}
	t.Logf("past %q, through %q, fresh %q", past.Error, through.Error, err)
}
