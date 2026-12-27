package singbox

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"net/http"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/core"
)

// TestResetNetworkEndsOpenConnections: after a sleep or on another network
// open connections are ended, so apps reconnect instead of waiting on
// sockets that are gone; the core keeps running and takes new ones.
func TestResetNetworkEndsOpenConnections(t *testing.T) {
	srv, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer srv.Close()
	go func() {
		for {
			c, err := srv.Accept()
			if err != nil {
				return
			}
			go func() { _, _ = io.Copy(c, c) }() // echo
		}
	}()

	c := New()
	if err := c.ResetNetwork(); err != core.ErrNotRunning {
		t.Fatalf("reset of a stopped core: %v", err)
	}
	port := freePort(t)
	if err := c.Start(proxyConfig(port, "DIRECT")); err != nil {
		t.Fatal(err)
	}
	defer c.Stop()
	dial := func() net.Conn {
		t.Helper()
		conn, err := net.Dial("tcp", fmt.Sprintf("127.0.0.1:%d", port))
		if err != nil {
			t.Fatal(err)
		}
		fmt.Fprintf(conn, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", srv.Addr(), srv.Addr())
		resp, err := http.ReadResponse(bufio.NewReader(conn), nil)
		if err != nil || resp.StatusCode != http.StatusOK {
			t.Fatalf("CONNECT: %v %v", resp, err)
		}
		return conn
	}
	a := dial()
	defer a.Close()
	// The inbound answers the CONNECT before the core has dialed the
	// server, and only a connection that got through is the core's to
	// end: wait for a byte to come back through it.
	_ = a.SetDeadline(time.Now().Add(3 * time.Second))
	if _, err := a.Write([]byte{'x'}); err != nil {
		t.Fatal(err)
	}
	if _, err := io.ReadFull(a, make([]byte, 1)); err != nil {
		t.Fatalf("no echo through the core: %v", err)
	}

	if err := c.ResetNetwork(); err != nil {
		t.Fatal(err)
	}
	_ = a.SetReadDeadline(time.Now().Add(3 * time.Second))
	if _, err := a.Read(make([]byte, 1)); err == nil || isTimeout(err) {
		t.Fatalf("the open connection was not ended: %v", err)
	}
	if !c.Running() {
		t.Fatal("the core stopped")
	}
	b := dial() // new connections work
	b.Close()
}
