package main

import (
	"bufio"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"sync"
	"sync/atomic"
	"time"
)

// upstream is the profile's node and everything behind it: a SOCKS5 server
// on loopback that connects nowhere. Whatever name a request asks for, on
// port 80, the HTTP server in this program answers; other ports are
// refused. So apps' own checks through the node stay on this machine too.
type upstream struct {
	ln     net.Listener
	conns  chan net.Conn
	closed chan struct{}
	srv    *http.Server
	served atomic.Int64 // answered /1k requests
	bytes  atomic.Int64 // bytes sent by /stream
}

func startUpstream() (*upstream, error) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	u := &upstream{ln: ln, conns: make(chan net.Conn), closed: make(chan struct{})}
	kb := make([]byte, 1024)
	for i := range kb {
		kb[i] = 'x'
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/1k", func(w http.ResponseWriter, _ *http.Request) {
		u.served.Add(1)
		_, _ = w.Write(kb)
	})
	mux.HandleFunc("/stream", u.stream)
	mux.HandleFunc("/", func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) })
	u.srv = &http.Server{Handler: mux, ReadHeaderTimeout: 10 * time.Second}
	go func() { _ = u.srv.Serve(chanListener{u}) }()
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go u.handshake(c)
		}
	}()
	return u, nil
}

func (u *upstream) port() int { return u.ln.Addr().(*net.TCPAddr).Port }

func (u *upstream) close() {
	close(u.closed)
	_ = u.ln.Close()
	_ = u.srv.Close()
}

// stream sends ?bps= bytes a second, ten times a second, until the client
// goes.
func (u *upstream) stream(w http.ResponseWriter, r *http.Request) {
	bps, err := strconv.Atoi(r.URL.Query().Get("bps"))
	if err != nil || bps < 10 {
		http.Error(w, "bps", http.StatusBadRequest)
		return
	}
	chunk := make([]byte, bps/10)
	t := time.NewTicker(100 * time.Millisecond)
	defer t.Stop()
	for {
		n, err := w.Write(chunk)
		u.bytes.Add(int64(n))
		if err != nil {
			return
		}
		_ = http.NewResponseController(w).Flush()
		select {
		case <-r.Context().Done():
			return
		case <-u.closed:
			return
		case <-t.C:
		}
	}
}

// handshake speaks the server side of SOCKS5 (no auth, CONNECT) and hands
// the connection to the HTTP server.
func (u *upstream) handshake(c net.Conn) {
	_ = c.SetDeadline(time.Now().Add(10 * time.Second))
	br := bufio.NewReader(c)
	port, err := socksRequest(br, c)
	if err != nil {
		_ = c.Close()
		return
	}
	if port != 80 {
		_, _ = c.Write([]byte{5, 5, 0, 1, 0, 0, 0, 0, 0, 0}) // connection refused
		_ = c.Close()
		return
	}
	if _, err := c.Write([]byte{5, 0, 0, 1, 0, 0, 0, 0, 0, 0}); err != nil {
		_ = c.Close()
		return
	}
	_ = c.SetDeadline(time.Time{})
	select {
	case u.conns <- &bufConn{Conn: c, r: br}:
	case <-u.closed:
		_ = c.Close()
	}
}

func socksRequest(r *bufio.Reader, w io.Writer) (port int, err error) {
	var h [2]byte
	if _, err = io.ReadFull(r, h[:]); err != nil {
		return 0, err
	}
	if h[0] != 5 {
		return 0, errors.New("not SOCKS5")
	}
	if _, err = r.Discard(int(h[1])); err != nil {
		return 0, err
	}
	if _, err = w.Write([]byte{5, 0}); err != nil {
		return 0, err
	}
	var q [4]byte
	if _, err = io.ReadFull(r, q[:]); err != nil {
		return 0, err
	}
	if q[1] != 1 {
		return 0, fmt.Errorf("command %d", q[1])
	}
	n := 0
	switch q[3] {
	case 1:
		n = 4
	case 4:
		n = 16
	case 3:
		l, err := r.ReadByte()
		if err != nil {
			return 0, err
		}
		n = int(l)
	default:
		return 0, fmt.Errorf("address type %d", q[3])
	}
	if _, err = r.Discard(n); err != nil {
		return 0, err
	}
	var p [2]byte
	if _, err = io.ReadFull(r, p[:]); err != nil {
		return 0, err
	}
	return int(binary.BigEndian.Uint16(p[:])), nil
}

// bufConn reads what the handshake's reader already took first.
type bufConn struct {
	net.Conn
	r *bufio.Reader
}

func (c *bufConn) Read(b []byte) (int, error) { return c.r.Read(b) }

type chanListener struct{ u *upstream }

func (l chanListener) Accept() (net.Conn, error) {
	select {
	case c := <-l.u.conns:
		return c, nil
	case <-l.u.closed:
		return nil, net.ErrClosed
	}
}
func (l chanListener) Close() error   { return nil }
func (l chanListener) Addr() net.Addr { return l.u.ln.Addr() }

// The traffic: what a busy but ordinary computer does, the same for every
// app and round.
const (
	requestsPerSecond = 20                     // each on a new connection
	hosts             = 200                    // names they rotate through
	downloadBps       = 10_000_000 / 8         // one steady download, 10 Mbit/s
	slowStreams       = 20                     // connections that stay open (chat, push)
	slowBps           = 1000                   // bytes a second on each
	requestTimeout    = 10 * time.Second       //
	redialAfter       = 500 * time.Millisecond // a stream that broke is opened again
)

// load is traffic through the app's proxy port.
type load struct {
	cancel context.CancelFunc
	wg     sync.WaitGroup
	sent   atomic.Int64
	failed atomic.Int64
}

func startLoad(proxy string) *load {
	ctx, cancel := context.WithCancel(context.Background())
	l := &load{cancel: cancel}
	tr := &http.Transport{Proxy: http.ProxyURL(&url.URL{Scheme: "socks5", Host: proxy}), DisableKeepAlives: true}
	hc := &http.Client{Transport: tr}
	get := func(ctx context.Context, u string) error {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
		if err != nil {
			return err
		}
		resp, err := hc.Do(req)
		if err != nil {
			return err
		}
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			return errors.New(resp.Status)
		}
		_, err = io.Copy(io.Discard, resp.Body)
		return err
	}
	stream := func(u string) {
		defer l.wg.Done()
		for ctx.Err() == nil {
			_ = get(ctx, u)
			select {
			case <-ctx.Done():
			case <-time.After(redialAfter):
			}
		}
	}
	l.wg.Add(1 + slowStreams)
	go stream(fmt.Sprintf("http://download.bench.test/stream?bps=%d", downloadBps))
	for i := 0; i < slowStreams; i++ {
		go stream(fmt.Sprintf("http://push%02d.bench.test/stream?bps=%d", i, slowBps))
	}
	l.wg.Add(1)
	go func() {
		defer l.wg.Done()
		t := time.NewTicker(time.Second / requestsPerSecond)
		defer t.Stop()
		for i := 0; ; i++ {
			select {
			case <-ctx.Done():
				return
			case <-t.C:
			}
			l.wg.Add(1)
			go func() {
				defer l.wg.Done()
				rctx, cancel := context.WithTimeout(ctx, requestTimeout)
				defer cancel()
				l.sent.Add(1)
				if err := get(rctx, fmt.Sprintf("http://site%03d.bench.test/1k", i%hosts)); err != nil && ctx.Err() == nil {
					l.failed.Add(1)
				}
			}()
		}
	}()
	return l
}

func (l *load) stop() {
	l.cancel()
	l.wg.Wait()
}
