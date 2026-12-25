package remote

import (
	"context"
	"errors"
	"net"
	"strings"

	"github.com/chenhg5/linker/internal/localpipe"
)

func dialEndpoint(ctx context.Context, endpoint string) (net.Conn, error) {
	if localpipe.IsPipePath(endpoint) {
		for _, label := range []string{"dev.linker.helper", "dev.linker.helper.preview"} {
			if strings.EqualFold(endpoint, `\\.\pipe\linker-helper-`+label) {
				return localpipe.DialService(ctx, label)
			}
		}
		return localpipe.DialContext(ctx, endpoint)
	}
	if strings.HasPrefix(endpoint, `\\`) || strings.HasPrefix(endpoint, "//") {
		return nil, errors.New("remote helper endpoints are not allowed")
	}
	// Retain the existing Unix-socket transport on Windows versions which
	// support AF_UNIX, including the portable remote protocol tests.
	var d net.Dialer
	return d.DialContext(ctx, "unix", endpoint)
}
