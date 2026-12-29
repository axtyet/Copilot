package dnstt

import (
	"bytes"
	"context"
	"crypto/rand"
	"errors"
	"io"
	"net"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/dnstt/testserver"
	"github.com/chenhg5/linker/internal/node"
	"www.bamsoftware.com/git/dnstt.git/dns"
	"www.bamsoftware.com/git/dnstt.git/noise"
)

// tunnel is a dnstt server on loopback UDP that forwards to an echo
// server, and the client settings to reach it.
type tunnel struct {
	cfg     Config
	queries atomic.Int64
}

func startTunnel(t *testing.T) *tunnel {
	t.Helper()
	echo, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { echo.Close() })
	go func() {
		for {
			c, err := echo.Accept()
			if err != nil {
				return
			}
			go func() { io.Copy(c, c); c.Close() }()
		}
	}()

	priv, err := noise.GeneratePrivkey()
	if err != nil {
		t.Fatal(err)
	}
	udp, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { udp.Close() })
	domain, _ := dns.ParseName("t.example.com")
	go testserver.Run(priv, domain, echo.Addr().String(), udp)

	tn := &tunnel{}
	server := udp.LocalAddr().String()
	tn.cfg = Config{
		Domain:    "t.example.com",
		PublicKey: noise.PubkeyFromPrivkey(priv),
		Exchange: func(ctx context.Context, q []byte) ([]byte, error) {
			tn.queries.Add(1)
			var d net.Dialer
			c, err := d.DialContext(ctx, "udp", server)
			if err != nil {
				return nil, err
			}
			defer c.Close()
			if dl, ok := ctx.Deadline(); ok {
				c.SetDeadline(dl)
			}
			stop := context.AfterFunc(ctx, func() { c.SetDeadline(time.Now()) })
			defer stop()
			if _, err := c.Write(q); err != nil {
				return nil, err
			}
			buf := make([]byte, 4096)
			n, err := c.Read(buf)
			if err != nil {
				return nil, err
			}
			return buf[:n], nil
		},
	}
	return tn
}

func roundTrip(t *testing.T, c net.Conn, size int) {
	t.Helper()
	want := make([]byte, size)
	rand.Read(want)
	errc := make(chan error, 1)
	go func() {
		_, err := c.Write(want)
		errc <- err
	}()
	got := make([]byte, size)
	c.SetReadDeadline(time.Now().Add(60 * time.Second))
	if _, err := io.ReadFull(c, got); err != nil {
		t.Fatalf("read: %v", err)
	}
	if err := <-errc; err != nil {
		t.Fatalf("write: %v", err)
	}
	if !bytes.Equal(got, want) {
		t.Fatal("echo differs")
	}
}

func TestDialEchoes(t *testing.T) {
	tn := startTunnel(t)
	c, err := New(tn.cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	// Two streams at once share one session.
	a, err := c.Dial(ctx)
	if err != nil {
		t.Fatal(err)
	}
	b, err := c.Dial(ctx)
	if err != nil {
		t.Fatal(err)
	}
	done := make(chan struct{})
	go func() { defer close(done); roundTrip(t, b, 20_000) }()
	roundTrip(t, a, 64<<10)
	<-done
	a.Close()
	b.Close()
	if !c.Active() {
		t.Fatal("session closed right after its streams")
	}
}

// The dial's deadline bounds the handshake only: the session lives on.
func TestSessionOutlivesDialDeadline(t *testing.T) {
	tn := startTunnel(t)
	c, err := New(tn.cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	s, err := c.Dial(ctx)
	if err != nil {
		t.Fatal(err)
	}
	<-ctx.Done()
	cancel()
	time.Sleep(time.Second)
	roundTrip(t, s, 4000)
	s.Close()
}

func TestIdleSessionCloses(t *testing.T) {
	tn := startTunnel(t)
	cfg := tn.cfg
	cfg.IdleTimeout = 300 * time.Millisecond
	c, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	s, err := c.Dial(ctx)
	if err != nil {
		t.Fatal(err)
	}
	roundTrip(t, s, 1000)
	s.Close()
	deadline := time.Now().Add(5 * time.Second)
	for c.Active() {
		if time.Now().After(deadline) {
			t.Fatal("idle session still open")
		}
		time.Sleep(20 * time.Millisecond)
	}
	// No more queries once closed (one may still be in flight).
	n := tn.queries.Load()
	time.Sleep(1500 * time.Millisecond)
	if extra := tn.queries.Load() - n; extra > DefaultSenders {
		t.Fatalf("%d queries after the session closed", extra)
	}
	// A new Dial makes a new session.
	s, err = c.Dial(ctx)
	if err != nil {
		t.Fatal(err)
	}
	roundTrip(t, s, 1000)
	s.Close()
}

func TestDialFailsWithoutServer(t *testing.T) {
	priv, _ := noise.GeneratePrivkey()
	var calls atomic.Int64
	c, err := New(Config{
		Domain:    "t.example.com",
		PublicKey: noise.PubkeyFromPrivkey(priv),
		Exchange: func(ctx context.Context, q []byte) ([]byte, error) {
			calls.Add(1)
			return nil, errors.New("no answer")
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 1500*time.Millisecond)
	defer cancel()
	start := time.Now()
	if _, err := c.Dial(ctx); err == nil {
		t.Fatal("dial worked without a server")
	}
	if d := time.Since(start); d > 5*time.Second {
		t.Fatalf("dial took %v", d)
	}
	if c.Active() {
		t.Fatal("a failed session stayed")
	}
	// Failures back off: far fewer queries than without the pause.
	if n := calls.Load(); n > 40 {
		t.Fatalf("%d queries in 1.5 s against a failing resolver", n)
	}
}

func TestClosedClientRefuses(t *testing.T) {
	tn := startTunnel(t)
	c, err := New(tn.cfg)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	s, err := c.Dial(ctx)
	if err != nil {
		t.Fatal(err)
	}
	c.Close()
	if _, err := s.Write([]byte("x")); err == nil {
		// smux may accept one write into its buffer; a read must fail.
		s.SetReadDeadline(time.Now().Add(2 * time.Second))
		if _, err := s.Read(make([]byte, 1)); err == nil {
			t.Fatal("stream works after Close")
		}
	}
	if _, err := c.Dial(ctx); !errors.Is(err, net.ErrClosed) {
		t.Fatalf("Dial after Close: %v", err)
	}
}

func TestNewChecks(t *testing.T) {
	priv, _ := noise.GeneratePrivkey()
	pub := noise.PubkeyFromPrivkey(priv)
	ex := func(context.Context, []byte) ([]byte, error) { return nil, nil }
	long := "a" + string(bytes.Repeat([]byte(".abcdefghijklmnopqrstuvwxyz0123456789"), 5)) + ".com"
	for name, cfg := range map[string]Config{
		"no domain":   {PublicKey: pub, Exchange: ex},
		"short key":   {Domain: "t.example.com", PublicKey: pub[:16], Exchange: ex},
		"no resolver": {Domain: "t.example.com", PublicKey: pub},
		"long domain": {Domain: long, PublicKey: pub, Exchange: ex},
	} {
		if _, err := New(cfg); err == nil {
			t.Errorf("%s: no error", name)
		}
	}
	if _, err := ParsePublicKey("zz"); err == nil {
		t.Error("ParsePublicKey took zz")
	}
	if k, err := ParsePublicKey(noise.EncodeKey(pub)); err != nil || !bytes.Equal(k, pub) {
		t.Errorf("ParsePublicKey: %v", err)
	}
}

func TestRateLimited(t *testing.T) {
	if !rateLimited(errors.New("unexpected status: 429 Too Many Requests")) {
		t.Error("429 not seen")
	}
	if rateLimited(errors.New("i/o timeout")) {
		t.Error("timeout taken as 429")
	}
}

// A domain the node check takes is one the tunnel takes, and the other
// way round: a line that passed the check must not stop the core.
func TestNodeCheckMatchesTunnel(t *testing.T) {
	priv, _ := noise.GeneratePrivkey()
	pub := noise.PubkeyFromPrivkey(priv)
	ex := func(context.Context, []byte) ([]byte, error) { return nil, nil }
	for n := 1; n <= 160; n++ {
		label := strings.Repeat("a", min(n, 63))
		domain := label
		for len(domain) < n {
			domain += "." + strings.Repeat("b", min(n-len(domain)-1, 63))
		}
		domain = strings.TrimSuffix(domain, ".")
		_, tunnelErr := New(Config{Domain: domain, PublicKey: pub, Exchange: ex})
		line := node.Node{Name: "T", Type: node.TypeSOCKS, Server: "127.0.0.1", Port: 1080,
			DNSTT: &node.DNSTT{Domain: domain, PublicKey: noise.EncodeKey(pub)}}
		lineErr := line.Validate()
		if (tunnelErr == nil) != (lineErr == nil) {
			t.Fatalf("domain of %d bytes: tunnel %v, node check %v", len(domain), tunnelErr, lineErr)
		}
		if got, want := node.DNSTTRoom(domain), MTU(mustDomain(t, domain)); got != want {
			t.Fatalf("domain of %d bytes: room %d, tunnel %d", len(domain), got, want)
		}
	}
}

func mustDomain(t *testing.T, s string) dns.Name {
	n, err := ParseDomain(s)
	if err != nil {
		t.Fatal(err)
	}
	return n
}

// A resolver that never answers.
func silentConfig(t *testing.T) Config {
	priv, _ := noise.GeneratePrivkey()
	return Config{Domain: "t.example.com", PublicKey: noise.PubkeyFromPrivkey(priv),
		Exchange: func(ctx context.Context, q []byte) ([]byte, error) {
			<-ctx.Done()
			return nil, ctx.Err()
		}}
}

// The core closes its lines on stop and on every reload: Close must not
// wait for a handshake that a silent resolver holds up.
func TestCloseEndsPendingHandshake(t *testing.T) {
	c, err := New(silentConfig(t))
	if err != nil {
		t.Fatal(err)
	}
	errc := make(chan error, 1)
	go func() {
		_, err := c.Dial(context.Background())
		errc <- err
	}()
	time.Sleep(300 * time.Millisecond) // the handshake is under way
	start := time.Now()
	c.Close()
	if d := time.Since(start); d > time.Second {
		t.Fatalf("Close took %v", d)
	}
	select {
	case err := <-errc:
		if !errors.Is(err, net.ErrClosed) {
			t.Fatalf("Dial: %v", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("Dial still waiting after Close")
	}
	if c.Active() {
		t.Fatal("a session after Close")
	}
}

// A Dial waiting for another's handshake gives up with its own context.
func TestDialWaitsWithItsOwnContext(t *testing.T) {
	c, err := New(silentConfig(t))
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	go c.Dial(context.Background())
	time.Sleep(200 * time.Millisecond)
	ctx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
	defer cancel()
	start := time.Now()
	if _, err := c.Dial(ctx); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("Dial: %v", err)
	}
	if d := time.Since(start); d > time.Second {
		t.Fatalf("Dial took %v", d)
	}
}

// Dials at once share one session.
func TestConcurrentDials(t *testing.T) {
	tn := startTunnel(t)
	c, err := New(tn.cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	conns := make(chan net.Conn, 4)
	errs := make(chan error, 4)
	for range 4 {
		go func() {
			s, err := c.Dial(ctx)
			if err != nil {
				errs <- err
				return
			}
			conns <- s
		}()
	}
	var sess *session
	for range 4 {
		select {
		case err := <-errs:
			t.Fatal(err)
		case s := <-conns:
			sc := s.(*streamConn)
			if sess != nil && sc.sess != sess {
				t.Fatal("two sessions")
			}
			sess = sc.sess
			roundTrip(t, s, 2000)
			s.Close()
		}
	}
}
