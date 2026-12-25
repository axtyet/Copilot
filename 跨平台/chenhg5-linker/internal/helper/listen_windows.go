package helper

import (
	"net"

	"github.com/chenhg5/linker/internal/localpipe"
)

func listenOwned(o Options) (net.Listener, func(), error) {
	ln, err := localpipe.Listen(o.Socket, o.OwnerSID)
	if err != nil {
		return nil, nil, err
	}
	// Closing the listener releases the NPFS name; a pipe is not a file to remove.
	return ln, func() {}, nil
}
