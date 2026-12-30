package singbox

import (
	"context"
	"crypto/tls"
	"errors"
	"net"
	"net/netip"
	"sync"
	"time"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"

	"github.com/chenhg5/linker/internal/core"
)

var _ core.PathChecker = (*Core)(nil)

// CheckPath implements core.PathChecker, in this process: past Linker it
// asks the direct DNS server and dials on the DIRECT outbound (bound to
// the physical network, as Linker's own sockets are, so not into its own
// TUN); through Linker it hands the router a connection as the TUN (or
// the proxy port) would, so the person's rules pick the line. Neither is
// kept in the connection list, the request history or the usage.
func (c *Core) CheckPath(ctx context.Context, req core.PathCheck) (core.PathTiming, error) {
	if err := core.ValidatePathCheck(req); err != nil {
		return core.PathTiming{}, err
	}
	b, err := c.running()
	if err != nil {
		return core.PathTiming{}, err
	}
	ctx, cancel := context.WithTimeout(ctx, core.PathDeadline(req))
	defer cancel()
	host, port, _ := net.SplitHostPort(req.Addr)
	if req.Through {
		return c.throughPath(ctx, b, host, port), nil
	}
	return c.pastPath(ctx, b, host, port, req.TLS), nil
}

// tlsFor is the client config of a check's handshake: the system's roots,
// or the test hook's.
func (c *Core) tlsFor(host string) *tls.Config {
	if h := c.probeTest; h != nil && h.tls != nil {
		cfg := h.tls.Clone()
		cfg.ServerName = host
		return cfg
	}
	return &tls.Config{ServerName: host, MinVersion: tls.VersionTLS12}
}

func (c *Core) dialAddr(addr string) string {
	if h := c.probeTest; h != nil && h.dialAddr != nil {
		return h.dialAddr(addr)
	}
	return addr
}

func (c *Core) pastPath(ctx context.Context, b *box.Box, host, port string, withTLS bool) (t core.PathTiming) {
	start := time.Now()
	defer func() { t.TotalMS = core.Millis(time.Since(start)) }()
	direct := directOutbound(b)
	if direct == nil {
		t.Error = "the core has no direct outbound"
		return t
	}
	ip, err := netip.ParseAddr(host)
	if err != nil {
		dnsStart := time.Now()
		addrs, err := c.LookupDirect(ctx, host)
		t.DNSMS = core.Millis(time.Since(dnsStart))
		if err != nil || len(addrs) == 0 {
			t.Error = "dns: " + errText(err, "no address")
			return t
		}
		ip = addrs[0]
	}
	connStart := time.Now()
	target := c.dialAddr(net.JoinHostPort(ip.String(), port))
	conn, err := direct.DialContext(ctx, N.NetworkTCP, M.ParseSocksaddr(target))
	t.ConnectMS = core.Millis(time.Since(connStart))
	if err != nil {
		t.Error = "connect: " + errText(err, "")
		return t
	}
	defer conn.Close()
	if !withTLS {
		return t
	}
	tlsStart := time.Now()
	err = tls.Client(conn, c.tlsFor(host)).HandshakeContext(ctx)
	t.TLSMS = core.Millis(time.Since(tlsStart))
	if err != nil {
		t.Error = "tls: " + errText(err, "")
	}
	return t
}

// throughPath gives the router one end of a pipe, as an inbound gives it
// an app's connection to host:port, and makes a TLS handshake on the other
// end: the time to a ready connection is what an app waits for, the
// rules, the line and its handshake included.
func (c *Core) throughPath(ctx context.Context, b *box.Box, host, port string) (t core.PathTiming) {
	start := time.Now()
	defer func() { t.TotalMS = core.Millis(time.Since(start)) }()
	in := checkInbound(b)
	if in == nil {
		t.Error = "the core has no inbound to check through"
		return t
	}
	dest := M.ParseSocksaddr(net.JoinHostPort(host, port))
	if c.probeTest != nil && c.probeTest.dialAddr != nil {
		// Tests reach a local server: the rules see its address.
		dest = M.ParseSocksaddr(c.dialAddr(net.JoinHostPort(host, port)))
	}
	pc := &pathConn{}
	ctx = context.WithValue(ctx, pathCheckKey{}, pc)
	app, routed := net.Pipe()
	defer app.Close()
	md := adapter.InboundContext{
		Inbound: in.Tag(), InboundType: in.Type(), Network: N.NetworkTCP,
		Source:      M.ParseSocksaddrHostPort("127.0.0.1", 0),
		Destination: dest,
	}
	done := make(chan struct{})
	go b.Router().RouteConnectionEx(ctx, routed, md, func(err error) {
		pc.fail(err)
		routed.Close()
		close(done)
	})
	err := tls.Client(app, c.tlsFor(host)).HandshakeContext(ctx)
	t.Outbound = pc.outbound(b)
	if err != nil {
		if rerr := pc.err(); rerr != nil {
			err = rerr
		}
		t.Error = errText(err, "")
	}
	app.Close()
	select {
	case <-done:
	case <-time.After(time.Second):
	}
	return t
}

// directOutbound is the DIRECT outbound.
func directOutbound(b *box.Box) adapter.Outbound {
	for _, ob := range b.Outbound().Outbounds() {
		if ob.Type() == C.TypeDirect {
			return ob
		}
	}
	return nil
}

// checkInbound is the inbound apps' connections come in on: the TUN's,
// else the first proxy port's.
func checkInbound(b *box.Box) adapter.Inbound {
	var first adapter.Inbound
	for _, in := range b.Inbound().Inbounds() {
		switch in.Type() {
		case C.TypeTun:
			return in
		case C.TypeMixed, C.TypeHTTP, C.TypeSOCKS:
			if first == nil {
				first = in
			}
		}
	}
	return first
}

func errText(err error, none string) string {
	if err == nil {
		return none
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return "timed out"
	}
	return err.Error()
}

type pathCheckKey struct{}

// pathConn is what the trackers learn of a check's connection.
type pathConn struct {
	mu   sync.Mutex
	ob   adapter.Outbound
	last error
}

func (p *pathConn) routed(ob adapter.Outbound) {
	p.mu.Lock()
	p.ob = ob
	p.mu.Unlock()
}

func (p *pathConn) fail(err error) {
	if err == nil {
		return
	}
	p.mu.Lock()
	if p.last == nil {
		p.last = err
	}
	p.mu.Unlock()
}

func (p *pathConn) err() error {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.last
}

// outbound names what the rules chose: a group by the line it uses now.
func (p *pathConn) outbound(b *box.Box) string {
	p.mu.Lock()
	ob := p.ob
	p.mu.Unlock()
	if ob == nil {
		return ""
	}
	return nowOf(b, ob)
}

// checkAware keeps a path check's connection out of the tracker it wraps
// (the connection list and usage, failure notes, speed limits) and tells
// the check which outbound the rules chose.
type checkAware struct{ adapter.ConnectionTracker }

func (t checkAware) RoutedConnection(ctx context.Context, conn net.Conn, md adapter.InboundContext, rule adapter.Rule, ob adapter.Outbound) net.Conn {
	if pc, ok := ctx.Value(pathCheckKey{}).(*pathConn); ok {
		pc.routed(ob)
		return conn
	}
	return t.ConnectionTracker.RoutedConnection(ctx, conn, md, rule, ob)
}
