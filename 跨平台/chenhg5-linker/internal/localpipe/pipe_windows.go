// Package localpipe provides owner-restricted byte streams for helper RPC.
// It does not install a service, run a core, or impersonate a client.
package localpipe

import (
	"context"
	"errors"
	"fmt"
	"net"
	"regexp"
	"runtime"
	"strings"
	"sync"

	"github.com/Microsoft/go-winio"
	"golang.org/x/sys/windows"
)

const (
	pipePrefix     = `\\.\pipe\`
	MaxConnections = 8
	systemSID      = "S-1-5-18"
)

var pipeName = regexp.MustCompile(`^[A-Za-z0-9]([A-Za-z0-9_.-]{0,198}[A-Za-z0-9])?$`)

// IsPipePath identifies the Windows local-pipe namespace, not a remote UNC path.
func IsPipePath(path string) bool {
	return strings.HasPrefix(strings.ToLower(path), pipePrefix)
}

func validatePath(path string) error {
	if !IsPipePath(path) || !pipeName.MatchString(path[len(pipePrefix):]) {
		return errors.New("helper pipe must have a local, flat ASCII name")
	}
	return nil
}

func descriptor(owner string) (string, string, error) {
	sid, err := windows.StringToSid(owner)
	if err != nil {
		return "", "", errors.New("a valid owner SID is required for the helper pipe")
	}
	canonical := sid.String()
	return "D:P(A;;GA;;;SY)(A;;GA;;;" + canonical + ")", canonical, nil
}

// Listen permits only the owner and LocalSystem, verifies each client's token,
// and bounds the number of accepted connections. Microsoft/go-winio v0.6.2
// uses FILE_CREATE for the first instance and FILE_PIPE_REJECT_REMOTE_CLIENTS,
// so an existing name is not taken over and SMB clients are rejected.
func Listen(path, ownerSID string) (net.Listener, error) {
	if err := validatePath(path); err != nil {
		return nil, err
	}
	sddl, owner, err := descriptor(ownerSID)
	if err != nil {
		return nil, err
	}
	ln, err := winio.ListenPipe(path, &winio.PipeConfig{
		SecurityDescriptor: sddl,
		MessageMode:        false,
		InputBufferSize:    4096,
		OutputBufferSize:   4096,
	})
	if err != nil {
		return nil, err
	}
	return &listener{Listener: ln, owner: owner, slots: make(chan struct{}, MaxConnections)}, nil
}

// DialContext uses anonymous SQOS (go-winio's default); a server cannot use
// this connection to impersonate the caller. Service identity validation is
// a separate responsibility of the service client before sending a config.
func DialContext(ctx context.Context, path string) (net.Conn, error) {
	if err := validatePath(path); err != nil {
		return nil, err
	}
	return winio.DialPipeContext(ctx, path)
}

// Identity is read from a process token, never supplied by the RPC client.
type Identity struct {
	PID uint32
	SID string
}

func processIdentity(pid uint32) (Identity, error) {
	if pid == 0 {
		return Identity{}, errors.New("pipe peer has no process identity")
	}
	p, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if err != nil {
		return Identity{}, fmt.Errorf("query pipe peer: %w", err)
	}
	defer windows.CloseHandle(p)
	var token windows.Token
	if err = windows.OpenProcessToken(p, windows.TOKEN_QUERY, &token); err != nil {
		return Identity{}, fmt.Errorf("query pipe peer token: %w", err)
	}
	defer token.Close()
	u, err := token.GetTokenUser()
	if err != nil {
		return Identity{}, fmt.Errorf("read pipe peer identity: %w", err)
	}
	return Identity{PID: pid, SID: u.User.Sid.String()}, nil
}

func identity(c net.Conn, query func(windows.Handle, *uint32) error) (Identity, error) {
	f, ok := c.(interface{ Fd() uintptr })
	if !ok {
		return Identity{}, errors.New("pipe connection has no handle")
	}
	defer runtime.KeepAlive(c)
	h := windows.Handle(f.Fd())
	if h == 0 || h == windows.InvalidHandle {
		return Identity{}, errors.New("pipe connection has an invalid handle")
	}
	var pid uint32
	if err := query(h, &pid); err != nil {
		return Identity{}, fmt.Errorf("query pipe peer process: %w", err)
	}
	return processIdentity(pid)
}

// ClientIdentity must be called on an accepted connection before handing it
// to another goroutine. This keeps the borrowed handle alive during the query.
func ClientIdentity(c net.Conn) (Identity, error) {
	return identity(c, windows.GetNamedPipeClientProcessId)
}

// ServerIdentity lets a service client check the server's token and SCM PID
// before it writes a private core config to the pipe.
func ServerIdentity(c net.Conn) (Identity, error) {
	return identity(c, windows.GetNamedPipeServerProcessId)
}

func allowed(c net.Conn, owner string) error {
	id, err := ClientIdentity(c)
	if err != nil {
		return err
	}
	if id.SID != owner && id.SID != systemSID {
		return errors.New("pipe peer is not the helper owner")
	}
	return nil
}

type listener struct {
	net.Listener
	owner string
	slots chan struct{}
}

func (l *listener) Accept() (net.Conn, error) {
	for {
		c, err := l.Listener.Accept()
		if err != nil {
			return nil, err
		}
		if allowed(c, l.owner) != nil {
			c.Close()
			continue
		}
		select {
		case l.slots <- struct{}{}:
			return &connection{Conn: c, release: func() { <-l.slots }}, nil
		default:
			c.Close()
		}
	}
}

type connection struct {
	net.Conn
	release func()
	once    sync.Once
}

func (c *connection) Close() error {
	err := c.Conn.Close()
	c.once.Do(c.release)
	return err
}

func (c *connection) Fd() uintptr {
	return c.Conn.(interface{ Fd() uintptr }).Fd()
}
