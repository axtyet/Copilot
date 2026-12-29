//go:build !with_mieru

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

var errNoMieru = errors.New("this build of Linker has no mieru support (built without the with_mieru tag)")

// registerMieru registers a linker-mieru outbound that refuses every
// connection: the config still loads, and the other lines work.
func registerMieru(registry *outbound.Registry) {
	outbound.Register[mieruOptions](registry, core.TypeMieru,
		func(_ context.Context, _ adapter.Router, _ log.ContextLogger, tag string, _ mieruOptions) (adapter.Outbound, error) {
			return &noMieru{Adapter: outbound.NewAdapter(core.TypeMieru, tag, []string{N.NetworkTCP, N.NetworkUDP}, nil)}, nil
		})
}

type noMieru struct{ outbound.Adapter }

func (*noMieru) DialContext(context.Context, string, M.Socksaddr) (net.Conn, error) {
	return nil, errNoMieru
}

func (*noMieru) ListenPacket(context.Context, M.Socksaddr) (net.PacketConn, error) {
	return nil, errNoMieru
}
