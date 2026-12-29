package singbox

import (
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/common/json/badoption"
)

// mieruOptions configure a linker-mieru outbound (core.TypeMieru): one
// mieru server, reached at server_port and at every port of server_ports
// ("2000-2010"), all over the one transport.
type mieruOptions struct {
	option.DialerOptions
	option.ServerOptions
	ServerPorts badoption.Listable[string] `json:"server_ports,omitempty"`
	// Transport is TCP or UDP (either case).
	Transport string `json:"transport,omitempty"`
	Username  string `json:"username,omitempty"`
	Password  string `json:"password,omitempty"`
	// Multiplexing is MULTIPLEXING_OFF, _LOW, _MIDDLE or _HIGH; empty is
	// mieru's default (low).
	Multiplexing string `json:"multiplexing,omitempty"`
	// HandshakeMode is HANDSHAKE_STANDARD or HANDSHAKE_NO_WAIT.
	HandshakeMode string `json:"handshake_mode,omitempty"`
	// TrafficPattern is mieru's encoded traffic pattern (base64), as the
	// server's operator gives it.
	TrafficPattern string `json:"traffic_pattern,omitempty"`
	// MTU is the UDP transport's packet size (1280 to 1500); 0 is
	// mieru's default.
	MTU int32 `json:"mtu,omitempty"`
}
