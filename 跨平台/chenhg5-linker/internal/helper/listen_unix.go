//go:build darwin || linux

package helper

import (
	"log"
	"net"
	"os"
	"path/filepath"
)

func listenOwned(o Options) (net.Listener, func(), error) {
	if err := os.MkdirAll(filepath.Dir(o.Socket), 0o755); err != nil {
		return nil, nil, err
	}
	_ = os.Remove(o.Socket)
	ln, err := net.Listen("unix", o.Socket)
	if err != nil {
		return nil, nil, err
	}
	cleanup := func() { _ = os.Remove(o.Socket) }
	if err = os.Chmod(o.Socket, 0o600); err == nil && os.Geteuid() == 0 && o.OwnerUID > 0 {
		err = os.Chown(o.Socket, o.OwnerUID, -1)
	}
	if err != nil {
		ln.Close()
		cleanup()
		return nil, nil, err
	}
	return &ownerListener{Listener: ln, uid: o.OwnerUID}, cleanup, nil
}

// ownerListener drops connections from anyone but the owner and root.
type ownerListener struct {
	net.Listener
	uid int
}

func (l *ownerListener) Accept() (net.Conn, error) {
	for {
		c, err := l.Listener.Accept()
		if err != nil {
			return nil, err
		}
		uid, err := peerUID(c)
		if err != nil || (uid != l.uid && uid != 0) {
			log.Printf("linker helper: refused a connection from uid %d (%v)", uid, err)
			c.Close()
			continue
		}
		return c, nil
	}
}
