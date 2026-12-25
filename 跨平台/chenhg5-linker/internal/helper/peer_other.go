//go:build !darwin && !linux

package helper

import (
	"errors"
	"net"
)

// peerUID is not available here: the helper runs on macOS and Linux.
func peerUID(net.Conn) (int, error) {
	return -1, errors.New("the Linker Helper runs on macOS and Linux")
}
