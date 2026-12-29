package dnstt

import (
	"context"
	"errors"
	"fmt"
	"net"
	"sync"
	"time"

	"github.com/xtaci/kcp-go/v5"
	"github.com/xtaci/smux"
	"www.bamsoftware.com/git/dnstt.git/dns"
	"www.bamsoftware.com/git/dnstt.git/noise"
	"www.bamsoftware.com/git/dnstt.git/turbotunnel"
)

const (
	// DefaultIdleTimeout closes a session that has had no stream this
	// long: an unused line sends no queries.
	DefaultIdleTimeout = 2 * time.Minute
	// DefaultSenders is how many queries may be in flight at once.
	DefaultSenders = 16
	// handshakeTimeout bounds the Noise handshake when the caller's
	// context has no deadline.
	handshakeTimeout = 30 * time.Second
)

// Config is one tunnel.
type Config struct {
	// Domain is the tunnel's domain, delegated to the server (t.example.com).
	Domain string
	// PublicKey is the server's Noise public key (32 bytes).
	PublicKey []byte
	// Exchange sends the queries.
	Exchange Exchange
	// Senders is how many queries may be in flight (DefaultSenders if 0).
	Senders int
	// MaxStreamBuffer and MaxReceiveBuffer bound what smux buffers per
	// stream and per session (dnstt's 1 MiB and smux's 4 MiB if 0).
	MaxStreamBuffer  int
	MaxReceiveBuffer int
	// IdleTimeout closes a session without streams (DefaultIdleTimeout
	// if 0).
	IdleTimeout time.Duration
}

// Client dials streams through one tunnel. The session (KCP, Noise, smux)
// is made on the first Dial, made again when it ends, and closed when idle.
type Client struct {
	cfg    Config
	domain dns.Name
	mtu    int

	// ctx ends with Close, and with it a handshake under way.
	ctx    context.Context
	cancel context.CancelFunc

	mu     sync.Mutex
	sess   *session
	closed bool
	// dialing is closed when the session being made is ready or failed:
	// one handshake at a time, made without holding mu.
	dialing chan struct{}
}

// session is one KCP connection, with its Noise channel and smux session,
// over its own DNS packet conn.
type session struct {
	ex      *exchangeConn
	pconn   *dnsPacketConn
	kcp     *kcp.UDPSession
	mux     *smux.Session
	streams int
	idle    *time.Timer
}

func (s *session) close() {
	if s.idle != nil {
		s.idle.Stop()
	}
	if s.mux != nil {
		s.mux.Close()
	}
	if s.kcp != nil {
		s.kcp.Close()
	}
	s.pconn.Close()
	s.ex.Close()
}

// ParseDomain checks a tunnel domain.
func ParseDomain(domain string) (dns.Name, error) {
	name, err := dns.ParseName(domain)
	if err != nil {
		return nil, fmt.Errorf("dnstt: domain %q: %w", domain, err)
	}
	if len(name) == 0 {
		return nil, fmt.Errorf("dnstt: domain %q is empty", domain)
	}
	return name, nil
}

// ParsePublicKey reads a server public key written in hex (64 digits), as
// dnstt-server writes server.pub.
func ParsePublicKey(s string) ([]byte, error) {
	k, err := noise.DecodeKey(s)
	if err != nil {
		return nil, fmt.Errorf("dnstt: public key: %w", err)
	}
	return k, nil
}

// dnsNameCapacity is how many bytes of data fit in a name under domain,
// after base32 (dnstt-client's computation).
func dnsNameCapacity(domain dns.Name) int {
	// Names must be 255 octets or shorter in total length.
	// https://tools.ietf.org/html/rfc1035#section-2.3.4
	capacity := 255
	// Subtract the length of the null terminator.
	capacity -= 1
	for _, label := range domain {
		// Subtract the length of the label and the length octet.
		capacity -= len(label) + 1
	}
	// Each label may be up to 63 bytes long and requires 64 bytes to
	// encode.
	capacity = capacity * 63 / 64
	// Base32 expands every 5 bytes to 8.
	capacity = capacity * 5 / 8
	return capacity
}

// MTU is the packet size the tunnel carries under domain.
func MTU(domain dns.Name) int {
	// clientid + padding length prefix + padding + data length prefix
	return dnsNameCapacity(domain) - 8 - 1 - numPadding - 1
}

// New checks cfg. It sends nothing until the first Dial.
func New(cfg Config) (*Client, error) {
	domain, err := ParseDomain(cfg.Domain)
	if err != nil {
		return nil, err
	}
	if len(cfg.PublicKey) != noise.KeyLen {
		return nil, fmt.Errorf("dnstt: public key is %d bytes, want %d", len(cfg.PublicKey), noise.KeyLen)
	}
	if cfg.Exchange == nil {
		return nil, errors.New("dnstt: no resolver")
	}
	mtu := MTU(domain)
	if mtu < 80 {
		return nil, fmt.Errorf("dnstt: domain %s leaves only %d bytes for data", cfg.Domain, mtu)
	}
	if cfg.Senders <= 0 {
		cfg.Senders = DefaultSenders
	}
	if cfg.IdleTimeout <= 0 {
		cfg.IdleTimeout = DefaultIdleTimeout
	}
	ctx, cancel := context.WithCancel(context.Background())
	return &Client{cfg: cfg, domain: domain, mtu: mtu, ctx: ctx, cancel: cancel}, nil
}

// Dial opens a stream to the server's upstream.
func (c *Client) Dial(ctx context.Context) (net.Conn, error) {
	for {
		c.mu.Lock()
		if c.closed {
			c.mu.Unlock()
			return nil, net.ErrClosed
		}
		if s := c.sess; s != nil && s.mux.IsClosed() {
			s.close()
			c.sess = nil
		}
		if s := c.sess; s != nil {
			defer c.mu.Unlock()
			stream, err := s.mux.OpenStream()
			if err != nil {
				s.close()
				c.sess = nil
				return nil, fmt.Errorf("dnstt: open stream: %w", err)
			}
			s.streams++
			if s.idle != nil {
				s.idle.Stop()
			}
			return &streamConn{Stream: stream, client: c, sess: s}, nil
		}
		if ch := c.dialing; ch != nil {
			// Another Dial is making the session: wait for it, then look
			// again (and make one if it failed).
			c.mu.Unlock()
			select {
			case <-ch:
				continue
			case <-ctx.Done():
				return nil, ctx.Err()
			}
		}
		ch := make(chan struct{})
		c.dialing = ch
		c.mu.Unlock()

		s, err := c.newSession(ctx)

		c.mu.Lock()
		c.dialing = nil
		close(ch)
		if err == nil && c.closed {
			s.close()
			err = net.ErrClosed
		}
		if err != nil {
			c.mu.Unlock()
			return nil, err
		}
		c.sess = s
		c.mu.Unlock()
	}
}

func (c *Client) newSession(ctx context.Context) (*session, error) {
	s := &session{ex: newExchangeConn(c.cfg.Exchange, c.cfg.Senders)}
	s.pconn = newDNSPacketConn(s.ex, turbotunnel.DummyAddr{}, c.domain)
	fail := func(err error) (*session, error) {
		s.close()
		return nil, err
	}
	conn, err := kcp.NewConn2(turbotunnel.DummyAddr{}, nil, 0, 0, s.pconn)
	if err != nil {
		return fail(fmt.Errorf("dnstt: KCP: %w", err))
	}
	s.kcp = conn
	// Permit coalescing the payloads of consecutive sends.
	conn.SetStreamMode(true)
	// Disable the dynamic congestion window (limit only by the maximum
	// of local and remote static windows).
	conn.SetNoDelay(0, 0, 0, 1)
	conn.SetWindowSize(turbotunnel.QueueSize/2, turbotunnel.QueueSize/2)
	if !conn.SetMtu(c.mtu) {
		return fail(fmt.Errorf("dnstt: KCP MTU %d", c.mtu))
	}

	// The Noise handshake waits for the server: bound it by closing the
	// connection, not by a deadline on it. noise starts its reader as the
	// handshake ends, and a read deadline still set then would end the
	// session later.
	// Close ends it too: the core closes its lines on every reload.
	hctx, cancel := context.WithTimeout(ctx, handshakeTimeout)
	defer cancel()
	stopClient := context.AfterFunc(c.ctx, cancel)
	defer stopClient()
	stop := context.AfterFunc(hctx, func() { conn.Close() })
	rw, err := noise.NewClient(conn, c.cfg.PublicKey)
	if !stop() {
		// Timed out, cancelled or closed; the connection is closed.
		switch {
		case c.ctx.Err() != nil:
			return fail(net.ErrClosed)
		case ctx.Err() != nil:
			err = ctx.Err()
		case err == nil:
			err = hctx.Err()
		}
		return fail(fmt.Errorf("dnstt: handshake with the server: %w", err))
	}
	if err != nil {
		return fail(fmt.Errorf("dnstt: handshake with the server: %w", err))
	}

	cfg := smux.DefaultConfig()
	cfg.Version = 2
	cfg.KeepAliveTimeout = c.cfg.IdleTimeout + time.Minute
	cfg.MaxStreamBuffer = 1 << 20 // dnstt's; smux's default is 64 KiB
	if c.cfg.MaxStreamBuffer > 0 {
		cfg.MaxStreamBuffer = c.cfg.MaxStreamBuffer
	}
	if c.cfg.MaxReceiveBuffer > 0 {
		cfg.MaxReceiveBuffer = c.cfg.MaxReceiveBuffer
	}
	mux, err := smux.Client(rw, cfg)
	if err != nil {
		return fail(fmt.Errorf("dnstt: smux: %w", err))
	}
	s.mux = mux
	return s, nil
}

// streamDone is called when a stream of s closes: the last one starts the
// idle timer.
func (c *Client) streamDone(s *session) {
	c.mu.Lock()
	defer c.mu.Unlock()
	s.streams--
	if s.streams > 0 || c.sess != s {
		return
	}
	if s.idle == nil {
		s.idle = time.AfterFunc(c.cfg.IdleTimeout, func() { c.closeIdle(s) })
	} else {
		s.idle.Reset(c.cfg.IdleTimeout)
	}
}

func (c *Client) closeIdle(s *session) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.sess == s && s.streams == 0 {
		s.close()
		c.sess = nil
	}
}

// Active reports whether a session is open (tests).
func (c *Client) Active() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.sess != nil
}

// Close closes the session and its streams; Dial fails afterwards.
func (c *Client) Close() error {
	c.cancel() // first: a handshake under way ends now
	c.mu.Lock()
	defer c.mu.Unlock()
	c.closed = true
	if c.sess != nil {
		c.sess.close()
		c.sess = nil
	}
	return nil
}

// streamConn is one stream; closing it may leave its session idle.
type streamConn struct {
	*smux.Stream
	client *Client
	sess   *session
	once   sync.Once
}

func (s *streamConn) Close() error {
	err := s.Stream.Close()
	s.once.Do(func() { s.client.streamDone(s.sess) })
	return err
}
