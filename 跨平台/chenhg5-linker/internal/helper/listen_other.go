//go:build !darwin && !linux && !windows

package helper

import (
	"errors"
	"net"
)

func listenOwned(Options) (net.Listener, func(), error) {
	return nil, nil, errors.New("the Linker Helper has no transport on this platform")
}
