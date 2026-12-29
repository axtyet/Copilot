//go:build with_dnstt

package singbox

import (
	"context"
	"net"
	"os"

	"github.com/miekg/dns"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/adapter/outbound"
	"github.com/sagernet/sing-box/log"
	E "github.com/sagernet/sing/common/exceptions"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/service"

	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/dnstt"
)

func registerDNSTT(registry *outbound.Registry) {
	outbound.Register[dnsttOptions](registry, core.TypeDNSTT, newDNSTT)
}

type dnsttOutbound struct {
	outbound.Adapter
	logger log.ContextLogger
	client *dnstt.Client
}

func newDNSTT(ctx context.Context, _ adapter.Router, logger log.ContextLogger, tag string, options dnsttOptions) (adapter.Outbound, error) {
	key, err := dnstt.ParsePublicKey(options.PublicKey)
	if err != nil {
		return nil, err
	}
	if options.Resolver == "" {
		return nil, E.New("dnstt: resolver is required")
	}
	transports := service.FromContext[adapter.DNSTransportManager](ctx)
	if transports == nil {
		return nil, E.New("dnstt: no DNS servers")
	}
	transport, ok := transports.Transport(options.Resolver)
	if !ok {
		return nil, E.New("dnstt: DNS server ", options.Resolver, " not found")
	}
	client, err := dnstt.New(dnstt.Config{
		Domain:           options.Domain,
		PublicKey:        key,
		Exchange:         dnsttExchange(transport),
		MaxStreamBuffer:  dnsttMaxStreamBuffer,
		MaxReceiveBuffer: dnsttMaxReceiveBuffer,
	})
	if err != nil {
		return nil, err
	}
	return &dnsttOutbound{
		Adapter: outbound.NewAdapter(core.TypeDNSTT, tag, []string{N.NetworkTCP}, nil),
		logger:  logger,
		client:  client,
	}, nil
}

// dnsttExchange sends the tunnel's queries through a sing-box DNS
// server, straight to its transport: no cache, no DNS rules, no hosts.
func dnsttExchange(transport adapter.DNSTransport) dnstt.Exchange {
	return func(ctx context.Context, query []byte) ([]byte, error) {
		var msg dns.Msg
		if err := msg.Unpack(query); err != nil {
			return nil, err
		}
		resp, err := transport.Exchange(ctx, &msg)
		if err != nil {
			return nil, err
		}
		return resp.Pack()
	}
}

func (o *dnsttOutbound) DialContext(ctx context.Context, network string, destination M.Socksaddr) (net.Conn, error) {
	if N.NetworkName(network) != N.NetworkTCP {
		return nil, os.ErrInvalid
	}
	ctx, metadata := adapter.ExtendContext(ctx)
	metadata.Outbound = o.Tag()
	metadata.Destination = destination
	o.logger.InfoContext(ctx, "outbound tunnel stream for ", destination)
	return o.client.Dial(ctx)
}

func (o *dnsttOutbound) ListenPacket(context.Context, M.Socksaddr) (net.PacketConn, error) {
	return nil, os.ErrInvalid
}

func (o *dnsttOutbound) Close() error {
	return o.client.Close()
}
