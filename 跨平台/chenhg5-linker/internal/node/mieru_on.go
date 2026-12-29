//go:build with_mieru

package node

import (
	"fmt"
	"net"
	"strconv"
	"strings"

	mierutp "github.com/enfein/mieru/v3/apis/trafficpattern"
	mierupb "github.com/enfein/mieru/v3/pkg/appctl/appctlpb"
	"google.golang.org/protobuf/proto"
)

// MieruBuilt reports whether this build runs mieru lines (the with_mieru
// tag). Without it, mieru links and Clash or sing-box mieru lines are
// refused at import; such lines already in a profile refuse connections.
const MieruBuilt = true

// checkMieruPattern checks a traffic pattern as mieru would.
func checkMieruPattern(pattern string) error {
	tp, err := mierutp.Decode(pattern)
	if err == nil {
		err = mierutp.Validate(tp)
	}
	return err
}

// ParseMieruConfig reads mieru's full link, mieru://<base64 of its
// client configuration>, which may hold several profiles, each with
// several servers: one line per server (and per transport). The
// configuration's own ports and settings for the computer it came from
// (SOCKS5 port, logging, ...) are not lines and are ignored.
func ParseMieruConfig(raw string) ([]Node, error) {
	s := strings.TrimSpace(raw)
	if len(s) < len("mieru://") || !strings.EqualFold(s[:len("mieru://")], "mieru://") {
		return nil, fmt.Errorf("not a mieru link")
	}
	b, err := decodeB64(strings.TrimRight(s[len("mieru://"):], "/"))
	if err != nil {
		return nil, fmt.Errorf("mieru link: not base64")
	}
	var cfg mierupb.ClientConfig
	if err := proto.Unmarshal(b, &cfg); err != nil {
		return nil, fmt.Errorf("mieru link: not a mieru client configuration")
	}
	var out []Node
	for _, p := range cfg.GetProfiles() {
		user := p.GetUser()
		if user.GetPassword() == "" && user.GetHashedPassword() != "" {
			return nil, fmt.Errorf("mieru link: profile %q keeps only a hash of its password; share it with the password", p.GetProfileName())
		}
		var pattern string
		if tp := p.GetTrafficPattern(); tp != nil {
			pattern = mierutp.Encode(tp)
		}
		for _, srv := range p.GetServers() {
			host := firstNonEmpty(srv.GetDomainName(), srv.GetIpAddress())
			byTransport := map[string]*Node{}
			var order []string
			for _, b := range srv.GetPortBindings() {
				tr := b.GetProtocol().String()
				n := byTransport[tr]
				if n == nil {
					n = &Node{Type: TypeMieru, Server: host, Username: user.GetName(), Password: user.GetPassword()}
					n.Mieru = mieruOf(tr, mieruLevel(p), mieruHandshake(p), pattern, int(p.GetMtu()))
					byTransport[tr] = n
					order = append(order, tr)
				}
				switch {
				case b.GetPortRange() != "":
					n.Ports = append(n.Ports, b.GetPortRange())
				case n.Port == 0:
					n.Port = int(b.GetPort())
				default:
					n.Ports = append(n.Ports, strconv.Itoa(int(b.GetPort())))
				}
			}
			for _, tr := range order {
				n := byTransport[tr]
				if n.Port == 0 && len(n.Ports) > 0 {
					n.Port, _, _ = PortRange(n.Ports[0])
				}
				n.Name = p.GetProfileName()
				if len(p.GetServers()) > 1 || len(order) > 1 {
					n.Name += " " + net.JoinHostPort(host, strconv.Itoa(n.Port))
					if len(order) > 1 {
						n.Name += " " + tr
					}
				}
				if n.Name == "" {
					n.Name = net.JoinHostPort(host, strconv.Itoa(n.Port))
				}
				if err := n.Validate(); err != nil {
					return nil, fmt.Errorf("mieru link: %w", err)
				}
				out = append(out, *n)
			}
		}
	}
	if len(out) == 0 {
		return nil, fmt.Errorf("mieru link: no servers")
	}
	return out, nil
}

func mieruLevel(p *mierupb.ClientProfile) string {
	if p.GetMultiplexing() == nil || p.GetMultiplexing().Level == nil {
		return ""
	}
	return p.GetMultiplexing().GetLevel().String()
}

func mieruHandshake(p *mierupb.ClientProfile) string {
	if p.HandshakeMode == nil {
		return ""
	}
	return p.GetHandshakeMode().String()
}
