package singbox

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"net/http"
	"testing"
	"time"
)

// Closing connections works without the stats API, which phone configs
// leave out (compile.PlatformIOS / PlatformAndroid): the core closes them
// in process, one by id or all.
func TestCloseConnectionWithoutStatsAPI(t *testing.T) {
	// A server that accepts and holds connections open.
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
			go func() { _, _ = io.Copy(io.Discard, c) }()
		}
	}()

	port := freePort(t)
	cfg := fmt.Sprintf(`{"log":{"level":"error"},
"inbounds":[{"type":"mixed","tag":"tun-in","listen":"127.0.0.1","listen_port":%d}],
"outbounds":[{"type":"direct","tag":"DIRECT"}],
"route":{"final":"DIRECT"}}`, port)
	c := New()
	if err := c.Start([]byte(cfg)); err != nil {
		t.Fatal(err)
	}
	defer c.Stop()

	// dial opens a connection to srv through the core (HTTP CONNECT).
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
	// closed reports whether the core closed conn (a read ends).
	closed := func(conn net.Conn) bool {
		_ = conn.SetReadDeadline(time.Now().Add(3 * time.Second))
		_, err := conn.Read(make([]byte, 1))
		return err == io.EOF || (err != nil && !isTimeout(err))
	}
	waitConns := func(n int) []string {
		t.Helper()
		deadline := time.Now().Add(3 * time.Second)
		for {
			list, err := c.Connections()
			if err != nil {
				t.Fatal(err)
			}
			if len(list) >= n || time.Now().After(deadline) {
				ids := make([]string, len(list))
				for i, l := range list {
					ids[i] = l.ID
				}
				return ids
			}
			time.Sleep(20 * time.Millisecond)
		}
	}

	a := dial()
	defer a.Close()
	ids := waitConns(1)
	if len(ids) != 1 {
		t.Fatalf("connections: %v", ids)
	}
	if err := c.CloseConnection(ids[0]); err != nil {
		t.Fatalf("close one: %v", err)
	}
	if !closed(a) {
		t.Fatal("the connection stayed open")
	}
	// A connection that is gone already, or an id that is not one.
	if err := c.CloseConnection(ids[0]); err != nil {
		t.Fatalf("closing a closed connection: %v", err)
	}
	if err := c.CloseConnection("not-an-id"); err == nil {
		t.Fatal("a bad id was accepted")
	}

	b, d := dial(), dial()
	defer b.Close()
	defer d.Close()
	waitConns(2)
	if err := c.CloseConnection(""); err != nil {
		t.Fatalf("close all: %v", err)
	}
	if !closed(b) || !closed(d) {
		t.Fatal("close all left a connection open")
	}
}

func isTimeout(err error) bool {
	ne, ok := err.(net.Error)
	return ok && ne.Timeout()
}
