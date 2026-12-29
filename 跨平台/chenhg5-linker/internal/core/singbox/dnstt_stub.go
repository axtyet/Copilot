//go:build !with_dnstt

package singbox

import (
	"context"
	"errors"
	"net"

	"github.com/chenhg5/linker/internal/core"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/adapter/outbound"
	"github.com/sagernet/sing-box/log"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
)

var errNoDNSTT = errors.New("this build of Linker has no DNS tunnel (dnstt) support (built without the with_dnstt tag)")

// registerDNSTT registers a linker-dnstt outbound that refuses every
// connection: the config still loads, and the other lines work.
func registerDNSTT(registry *outbound.Registry) {
	outbound.Register[dnsttOptions](registry, core.TypeDNSTT,
		func(_ context.Context, _ adapter.Router, _ log.ContextLogger, tag string, _ dnsttOptions) (adapter.Outbound, error) {
			return &noDNSTT{Adapter: outbound.NewAdapter(core.TypeDNSTT, tag, []string{N.NetworkTCP}, nil)}, nil
		})
}

type noDNSTT struct{ outbound.Adapter }

func (*noDNSTT) DialContext(context.Context, string, M.Socksaddr) (net.Conn, error) {
	return nil, errNoDNSTT
}

func (*noDNSTT) ListenPacket(context.Context, M.Socksaddr) (net.PacketConn, error) {
	return nil, errNoDNSTT
}
