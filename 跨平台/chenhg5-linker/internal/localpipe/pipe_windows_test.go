package localpipe

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

var testSequence atomic.Uint64

func testOwner(t *testing.T) string {
	t.Helper()
	u, err := windows.GetCurrentProcessToken().GetTokenUser()
	if err != nil {
		t.Fatal(err)
	}
	return u.User.Sid.String()
}

func testName() string {
	return fmt.Sprintf(`\\.\pipe\linker-test-%d-%d`, os.Getpid(), testSequence.Add(1))
}

func testPair(t *testing.T) (net.Conn, net.Conn) {
	t.Helper()
	path := testName()
	ln, err := Listen(path, testOwner(t))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	accepted := make(chan net.Conn, 1)
	acceptError := make(chan error, 1)
	go func() {
		c, err := ln.Accept()
		if err != nil {
			acceptError <- err
			return
		}
		accepted <- c
	}()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	client, err := DialContext(ctx, path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { client.Close() })
	select {
	case server := <-accepted:
		t.Cleanup(func() { server.Close() })
		return client, server
	case err := <-acceptError:
		t.Fatal(err)
	case <-ctx.Done():
		t.Fatal(ctx.Err())
	}
	return nil, nil
}

func TestLocalPipeIdentityAndByteStream(t *testing.T) {
	client, server := testPair(t)
	for _, test := range []struct {
		conn  net.Conn
		query func(net.Conn) (Identity, error)
	}{{server, ClientIdentity}, {client, ServerIdentity}} {
		id, err := test.query(test.conn)
		if err != nil || id.PID != uint32(os.Getpid()) || id.SID != testOwner(t) {
			t.Fatalf("identity: %+v, %v", id, err)
		}
	}
	if err := allowed(server, testOwner(t)); err != nil {
		t.Fatal(err)
	}
	if testOwner(t) != systemSID && allowed(server, "S-1-5-21-1-2-3-4") == nil {
		t.Fatal("secondary SID check accepted the wrong owner")
	}
	payload := []byte("first\x00second\r\nthird")
	done := make(chan error, 1)
	go func() { _, err := client.Write(payload); done <- err }()
	_ = server.SetReadDeadline(time.Now().Add(5 * time.Second))
	got := make([]byte, len(payload))
	if _, err := io.ReadFull(server, got); err != nil || string(got) != string(payload) {
		t.Fatalf("byte stream: %q, %v", got, err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestPipeDACLIsProtectedAndOwnerOnly(t *testing.T) {
	_, server := testPair(t)
	h := windows.Handle(server.(interface{ Fd() uintptr }).Fd())
	sd, err := windows.GetSecurityInfo(h, windows.SE_FILE_OBJECT, windows.DACL_SECURITY_INFORMATION)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(sd.String(), "D:P") {
		t.Fatalf("pipe DACL is not protected: %s", sd.String())
	}
	acl, _, err := sd.DACL()
	if err != nil || acl == nil || acl.AceCount != 2 {
		t.Fatalf("unexpected ACL: %v, %v", acl, err)
	}
	seen := map[string]bool{}
	for i := uint32(0); i < uint32(acl.AceCount); i++ {
		var ace *windows.ACCESS_ALLOWED_ACE
		if err := windows.GetAce(acl, i, &ace); err != nil {
			t.Fatal(err)
		}
		if ace.Header.AceType != windows.ACCESS_ALLOWED_ACE_TYPE {
			t.Fatal("unexpected pipe ACE type")
		}
		sid := (*windows.SID)(unsafe.Pointer(&ace.SidStart)).String()
		if sid != testOwner(t) && sid != systemSID {
			t.Fatal("pipe ACL allows an unexpected principal")
		}
		seen[sid] = true
	}
	if !seen[testOwner(t)] || !seen[systemSID] {
		t.Fatal("pipe ACL is missing the owner or LocalSystem")
	}
}

func TestPipeRejectsInvalidNamesAndSID(t *testing.T) {
	for _, path := range []string{
		"", `\\server\pipe\x`, `\\.\pipe\`, `\\.\pipe\..`, `\\.\pipe\nested\x`,
		`\\.\pipe\name:stream`, `\\.\pipe\name.`, `\\.\pipe\` + strings.Repeat("a", 201),
	} {
		if ln, err := Listen(path, testOwner(t)); err == nil {
			ln.Close()
			t.Fatalf("accepted pipe path %q", path)
		}
		if c, err := DialContext(context.Background(), path); err == nil {
			c.Close()
			t.Fatalf("dial accepted pipe path %q", path)
		}
	}
	for _, sid := range []string{"", "not-a-sid", "S-1-5-21-1-2-3-4)(A;;GA;;;WD)"} {
		if ln, err := Listen(testName(), sid); err == nil {
			ln.Close()
			t.Fatal("accepted an invalid or injected SID")
		}
	}
}

func TestPipeNameCannotBeTakenOver(t *testing.T) {
	path := testName()
	ln, err := Listen(path, testOwner(t))
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	second, err := Listen(path, testOwner(t))
	if err == nil {
		second.Close()
		t.Fatal("a second listener took over an existing pipe name")
	}
}

func TestPipeClientWithoutOwnerAccessIsDenied(t *testing.T) {
	if testOwner(t) == systemSID {
		t.Skip("LocalSystem is deliberately permitted")
	}
	path := testName()
	ln, err := Listen(path, "S-1-5-21-1-2-3-4")
	if errors.Is(err, windows.ERROR_ACCESS_DENIED) {
		// Some Windows versions enforce the new object's DACL on the
		// creator's initial handle as well as on subsequent client opens.
		return
	}
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	c, err := DialContext(ctx, path)
	if err == nil {
		c.Close()
		t.Fatal("the non-owner opened the pipe")
	}
	if !errors.Is(err, windows.ERROR_ACCESS_DENIED) {
		t.Fatalf("expected the kernel ACL to deny access, got %v", err)
	}
}

func TestPipeConnectionLimitAndRelease(t *testing.T) {
	ln, err := Listen(testName(), testOwner(t))
	if err != nil {
		t.Fatal(err)
	}
	accepted := make(chan net.Conn, MaxConnections)
	done := make(chan struct{})
	go func() {
		defer close(done)
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			accepted <- c
		}
	}()
	var clients, servers []net.Conn
	t.Cleanup(func() {
		ln.Close()
		for _, c := range append(clients, servers...) {
			c.Close()
		}
		select {
		case <-done:
		case <-time.After(5 * time.Second):
			t.Error("pipe accept did not stop")
		}
	})
	dial := func() net.Conn {
		t.Helper()
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		c, err := DialContext(ctx, ln.Addr().String())
		if err != nil {
			t.Fatal(err)
		}
		clients = append(clients, c)
		return c
	}
	take := func() net.Conn {
		t.Helper()
		select {
		case c := <-accepted:
			servers = append(servers, c)
			return c
		case <-time.After(5 * time.Second):
			t.Fatal("owner connection was not accepted")
			return nil
		}
	}
	for i := 0; i < MaxConnections; i++ {
		dial()
		take()
	}
	extra := dial()
	_ = extra.SetReadDeadline(time.Now().Add(2 * time.Second))
	if _, err := extra.Read(make([]byte, 1)); err == nil {
		t.Fatal("unbounded extra connection remained usable")
	} else if e, ok := err.(net.Error); ok && e.Timeout() {
		t.Fatal("extra connection was retained instead of closed")
	}
	servers[0].Close()
	servers[0].Close()
	if n := len(ln.(*listener).slots); n != MaxConnections-1 {
		t.Fatalf("close did not release exactly one slot: %d", n)
	}
	dial()
	take()
}

func TestPipeIdentityErrorsFailClosed(t *testing.T) {
	a, b := net.Pipe()
	defer a.Close()
	defer b.Close()
	if _, err := ClientIdentity(a); err == nil {
		t.Fatal("accepted a connection without a pipe handle")
	}
	if err := allowed(a, testOwner(t)); err == nil {
		t.Fatal("unavailable credentials were accepted")
	}
	if _, err := processIdentity(0); err == nil {
		t.Fatal("accepted a missing process identity")
	}
}

func TestPipeDialHonorsCancellation(t *testing.T) {
	ln, err := Listen(testName(), testOwner(t))
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if c, err := DialContext(ctx, ln.Addr().String()); !errors.Is(err, context.Canceled) {
		if c != nil {
			c.Close()
		}
		t.Fatalf("canceled dial: %v", err)
	}
}
