//go:build with_mieru

package singbox

import (
	"context"
	"fmt"
	"io"
	"net"
	"os"
	"strings"
	"sync"

	mieruclient "github.com/enfein/mieru/v3/apis/client"
	mierucommon "github.com/enfein/mieru/v3/apis/common"
	mierumodel "github.com/enfein/mieru/v3/apis/model"
	mierutp "github.com/enfein/mieru/v3/apis/trafficpattern"
	mierupb "github.com/enfein/mieru/v3/pkg/appctl/appctlpb"
	mierulog "github.com/enfein/mieru/v3/pkg/log"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/adapter/outbound"
	"github.com/sagernet/sing-box/common/dialer"
	"github.com/sagernet/sing-box/log"
	E "github.com/sagernet/sing/common/exceptions"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/service"
	"google.golang.org/protobuf/proto"

	"github.com/chenhg5/linker/internal/core"
)

func init() {
	// mieru's logger writes to stdout until a client is made; nothing of
	// it should reach the daemon's or the Helper's output.
	mierulog.SetOutput(io.Discard)
}

func registerMieru(registry *outbound.Registry) {
	outbound.Register[mieruOptions](registry, core.TypeMieru, newMieru)
}

// mieruLine runs one mieru client in this process. The client starts on
// the first connection, not when the config is built: a config that is
// only checked opens nothing.
type mieruLine struct {
	outbound.Adapter
	logger log.ContextLogger
	config *mieruclient.ClientConfig

	mu     sync.Mutex
	client mieruclient.Client
	closed bool
}

func newMieru(ctx context.Context, _ adapter.Router, logger log.ContextLogger, tag string, options mieruOptions) (adapter.Outbound, error) {
	profile, err := MieruProfile(options)
	if err != nil {
		return nil, err
	}
	d, err := dialer.NewWithOptions(dialer.Options{
		Context:        ctx,
		Options:        options.DialerOptions,
		RemoteIsDomain: options.ServerIsDomain(),
	})
	if err != nil {
		return nil, err
	}
	md := mieruDialer{dialer: d}
	config := &mieruclient.ClientConfig{
		Profile:      profile,
		Dialer:       md,
		PacketDialer: md,
		// TCP: the server's name goes to the dialer, which resolves it
		// the way every line's server is resolved (domain_resolver).
		DNSConfig: &mierucommon.ClientDNSConfig{BypassDialerDNS: true},
	}
	if options.ServerIsDomain() {
		// UDP: mieru resolves the name itself before it listens.
		dnsRouter := service.FromContext[adapter.DNSRouter](ctx)
		var query adapter.DNSQueryOptions
		if rd, ok := d.(dialer.ResolveDialer); ok {
			query = rd.QueryOptions()
		}
		config.Resolver = mieruResolver{router: dnsRouter, options: query}
	}
	// Store checks the profile as mieru will use it.
	if err := mieruclient.NewClient().Store(config); err != nil {
		return nil, E.Cause(err, "mieru")
	}
	return &mieruLine{
		Adapter: outbound.NewAdapterWithDialerOptions(core.TypeMieru, tag, []string{N.NetworkTCP, N.NetworkUDP}, options.DialerOptions),
		logger:  logger,
		config:  config,
	}, nil
}

// MieruProfile turns the outbound's options into the mieru client
// profile they describe, or says what is wrong with them.
func MieruProfile(o mieruOptions) (*mierupb.ClientProfile, error) {
	if o.Server == "" {
		return nil, E.New("mieru: no server")
	}
	if o.Username == "" || o.Password == "" {
		return nil, E.New("mieru: a username and a password are needed")
	}
	var transport *mierupb.TransportProtocol
	switch strings.ToUpper(o.Transport) {
	case "", "TCP":
		transport = mierupb.TransportProtocol_TCP.Enum()
	case "UDP":
		transport = mierupb.TransportProtocol_UDP.Enum()
	default:
		return nil, E.New("mieru: transport ", o.Transport, ", want TCP or UDP")
	}
	server := &mierupb.ServerEndpoint{}
	if M.IsDomainName(o.Server) {
		server.DomainName = proto.String(o.Server)
	} else {
		server.IpAddress = proto.String(o.Server)
	}
	inRange := false
	for _, pr := range o.ServerPorts {
		pr = strings.ReplaceAll(strings.TrimSpace(pr), ":", "-") // sing-box writes ranges with a colon
		var lo, hi int
		if n, err := fmt.Sscanf(pr, "%d-%d", &lo, &hi); err != nil || n != 2 {
			if _, err := fmt.Sscanf(pr, "%d", &lo); err != nil {
				return nil, E.New("mieru: server_ports: ", pr, " is not a port or a range")
			}
			hi = lo
		}
		if lo < 1 || hi > 65535 || lo > hi {
			return nil, E.New("mieru: server_ports: ", pr, " is out of range")
		}
		inRange = inRange || (int(o.ServerPort) >= lo && int(o.ServerPort) <= hi)
		b := &mierupb.PortBinding{Protocol: transport}
		if lo == hi {
			b.Port = proto.Int32(int32(lo))
		} else {
			b.PortRange = proto.String(fmt.Sprintf("%d-%d", lo, hi))
		}
		server.PortBindings = append(server.PortBindings, b)
	}
	if o.ServerPort != 0 && !inRange {
		server.PortBindings = append([]*mierupb.PortBinding{{Port: proto.Int32(int32(o.ServerPort)), Protocol: transport}}, server.PortBindings...)
	}
	if len(server.PortBindings) == 0 {
		return nil, E.New("mieru: no server port")
	}
	profile := &mierupb.ClientProfile{
		ProfileName: proto.String("linker"),
		User:        &mierupb.User{Name: proto.String(o.Username), Password: proto.String(o.Password)},
		Servers:     []*mierupb.ServerEndpoint{server},
	}
	if o.MTU != 0 {
		profile.Mtu = proto.Int32(o.MTU)
	}
	if o.Multiplexing != "" {
		v, ok := mierupb.MultiplexingLevel_value[strings.ToUpper(o.Multiplexing)]
		if !ok {
			return nil, E.New("mieru: multiplexing ", o.Multiplexing, ", want MULTIPLEXING_OFF, _LOW, _MIDDLE or _HIGH")
		}
		profile.Multiplexing = &mierupb.MultiplexingConfig{Level: mierupb.MultiplexingLevel(v).Enum()}
	}
	if o.HandshakeMode != "" {
		v, ok := mierupb.HandshakeMode_value[strings.ToUpper(o.HandshakeMode)]
		if !ok {
			return nil, E.New("mieru: handshake_mode ", o.HandshakeMode, ", want HANDSHAKE_STANDARD or HANDSHAKE_NO_WAIT")
		}
		profile.HandshakeMode = mierupb.HandshakeMode(v).Enum()
	}
	if o.TrafficPattern != "" {
		tp, err := mierutp.Decode(o.TrafficPattern)
		if err != nil {
			return nil, E.Cause(err, "mieru: traffic_pattern")
		}
		if err := mierutp.Validate(tp); err != nil {
			return nil, E.Cause(err, "mieru: traffic_pattern")
		}
		profile.TrafficPattern = tp
	}
	return profile, nil
}

// running returns the line's client, started on first use.
func (m *mieruLine) running() (mieruclient.Client, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.closed {
		return nil, net.ErrClosed
	}
	if m.client != nil {
		return m.client, nil
	}
	c := mieruclient.NewClient()
	if err := c.Store(m.config); err != nil {
		return nil, E.Cause(err, "mieru")
	}
	if err := c.Start(); err != nil {
		return nil, E.Cause(err, "mieru")
	}
	m.client = c
	return c, nil
}

func (m *mieruLine) DialContext(ctx context.Context, network string, destination M.Socksaddr) (net.Conn, error) {
	ctx, metadata := adapter.ExtendContext(ctx)
	metadata.Outbound = m.Tag()
	metadata.Destination = destination
	c, err := m.running()
	if err != nil {
		return nil, err
	}
	switch N.NetworkName(network) {
	case N.NetworkTCP:
		m.logger.InfoContext(ctx, "outbound connection to ", destination)
		return c.DialContext(ctx, mieruAddr(destination, "tcp"))
	case N.NetworkUDP:
		m.logger.InfoContext(ctx, "outbound packet connection to ", destination)
		pc, err := m.dialUDP(ctx, c, destination)
		if err != nil {
			return nil, err
		}
		return &mieruPacketStream{PacketConn: pc, remote: destination}, nil
	}
	return nil, os.ErrInvalid
}

func (m *mieruLine) ListenPacket(ctx context.Context, destination M.Socksaddr) (net.PacketConn, error) {
	ctx, metadata := adapter.ExtendContext(ctx)
	metadata.Outbound = m.Tag()
	metadata.Destination = destination
	c, err := m.running()
	if err != nil {
		return nil, err
	}
	m.logger.InfoContext(ctx, "outbound packet connection to ", destination)
	return m.dialUDP(ctx, c, destination)
}

// dialUDP opens a UDP association: mieru carries its packets inside a
// stream to the server.
func (m *mieruLine) dialUDP(ctx context.Context, c mieruclient.Client, destination M.Socksaddr) (net.PacketConn, error) {
	conn, err := c.DialContext(ctx, mieruAddr(destination, "udp"))
	if err != nil {
		return nil, err
	}
	return mierucommon.NewUDPAssociateWrapper(mierucommon.NewPacketOverStreamTunnel(conn)), nil
}

func (m *mieruLine) Close() error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.closed = true
	if m.client != nil {
		return m.client.Stop()
	}
	return nil
}

func mieruAddr(sa M.Socksaddr, network string) mierumodel.NetAddrSpec {
	spec := mierumodel.NetAddrSpec{Net: network}
	spec.Port = int(sa.Port)
	if sa.IsFqdn() {
		spec.FQDN = sa.Fqdn
	} else {
		spec.IP = sa.Addr.AsSlice()
	}
	return spec
}

// mieruDialer reaches the mieru server through the line's sing-box
// dialer (detour, interface binding, Android's protect).
type mieruDialer struct{ dialer N.Dialer }

func (d mieruDialer) DialContext(ctx context.Context, network, address string) (net.Conn, error) {
	return d.dialer.DialContext(ctx, network, M.ParseSocksaddr(address))
}

func (d mieruDialer) ListenPacket(ctx context.Context, _, _, raddr string) (net.PacketConn, error) {
	return d.dialer.ListenPacket(ctx, M.ParseSocksaddr(raddr))
}

// mieruResolver looks up the server's name through the core's DNS, as
// the line's dialer would.
type mieruResolver struct {
	router  adapter.DNSRouter
	options adapter.DNSQueryOptions
}

func (r mieruResolver) LookupIP(ctx context.Context, network, host string) ([]net.IP, error) {
	if r.router == nil {
		return nil, E.New("mieru: no resolver for ", host)
	}
	addrs, err := r.router.Lookup(ctx, host, r.options)
	if err != nil {
		return nil, err
	}
	var out []net.IP
	for _, a := range addrs {
		if (network == "ip4" && !a.Is4()) || (network == "ip6" && !a.Is6()) {
			continue
		}
		out = append(out, net.IP(a.Unmap().AsSlice()))
	}
	if len(out) == 0 {
		return nil, E.New("mieru: no ", network, " address for ", host)
	}
	return out, nil
}

// mieruPacketStream is a UDP association used as a connected net.Conn
// (DialContext with udp): every write goes to remote.
type mieruPacketStream struct {
	net.PacketConn
	remote M.Socksaddr
}

func (s *mieruPacketStream) Read(b []byte) (int, error) {
	n, _, err := s.PacketConn.ReadFrom(b)
	return n, err
}

func (s *mieruPacketStream) Write(b []byte) (int, error) {
	return s.PacketConn.WriteTo(b, s.remote)
}

func (s *mieruPacketStream) RemoteAddr() net.Addr { return s.remote }

var (
	_ mierucommon.Dialer       = mieruDialer{}
	_ mierucommon.PacketDialer = mieruDialer{}
	_ mierucommon.DNSResolver  = mieruResolver{}
)
