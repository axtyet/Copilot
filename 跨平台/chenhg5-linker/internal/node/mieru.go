package node

import (
	"fmt"
	"net"
	"net/netip"
	"net/url"
	"strconv"
	"strings"

	"golang.org/x/net/idna"
)

// Mieru holds a mieru line's settings (Type mieru). Its user name and
// password are the node's Username and Password; Ports are more server
// ports or ranges ("2000-2010"), all with the same transport.
type Mieru struct {
	// Transport is TCP (the default) or UDP.
	Transport string `yaml:"transport,omitempty" json:"transport,omitempty"`
	// Multiplexing is MULTIPLEXING_OFF, MULTIPLEXING_LOW (mieru's
	// default), MULTIPLEXING_MIDDLE or MULTIPLEXING_HIGH.
	Multiplexing string `yaml:"multiplexing,omitempty" json:"multiplexing,omitempty"`
	// HandshakeMode is HANDSHAKE_STANDARD (the default) or
	// HANDSHAKE_NO_WAIT.
	HandshakeMode string `yaml:"handshake_mode,omitempty" json:"handshake_mode,omitempty"`
	// TrafficPattern is mieru's encoded traffic pattern (base64), as the
	// server's operator gives it: it shapes what the client sends.
	TrafficPattern string `yaml:"traffic_pattern,omitempty" json:"traffic_pattern,omitempty"`
	// MTU is the UDP transport's packet size, 1280 to 1500; 0 is
	// mieru's default (1400).
	MTU int `yaml:"mtu,omitempty" json:"mtu,omitempty"`
	// Unknown keeps keys this version does not know, so saving a profile
	// in an older Linker does not drop a newer one's settings.
	Unknown map[string]any `yaml:",inline" json:"-"`
}

// MieruMultiplexing and MieruHandshakeModes are the values mieru takes.
var (
	MieruMultiplexing   = []string{"MULTIPLEXING_OFF", "MULTIPLEXING_LOW", "MULTIPLEXING_MIDDLE", "MULTIPLEXING_HIGH"}
	MieruHandshakeModes = []string{"HANDSHAKE_STANDARD", "HANDSHAKE_NO_WAIT"}
)

// mieruMaxName is mieru's limit on a user name and a password (bytes).
const mieruMaxName = 64

// validateMieru checks what mieru itself would refuse, so a bad line is
// stopped here, not when the core starts.
func (n *Node) validateMieru(need bool) error {
	if need && (n.Username == "" || n.Password == "") {
		return fmt.Errorf("node %q: mieru needs a username and a password", n.Name)
	}
	if len(n.Username) > mieruMaxName || len(n.Password) > mieruMaxName {
		return fmt.Errorf("node %q: mieru's username and password are at most %d bytes", n.Name, mieruMaxName)
	}
	if n.Transport != nil {
		return fmt.Errorf("node %q: a mieru line takes no %s transport; mieru's own is TCP or UDP (mieru.transport)", n.Name, n.Transport.Type)
	}
	if n.Server != "" {
		if _, err := MieruServer(n.Server); err != nil {
			return fmt.Errorf("node %q: mieru %v", n.Name, err)
		}
	}
	m := n.Mieru
	if m == nil {
		return nil
	}
	switch strings.ToUpper(m.Transport) {
	case "", "TCP", "UDP":
	default:
		return fmt.Errorf("node %q: mieru transport %q, want TCP or UDP", n.Name, m.Transport)
	}
	if m.Multiplexing != "" && !containsFold(MieruMultiplexing, m.Multiplexing) {
		return fmt.Errorf("node %q: mieru multiplexing %q, want one of %s", n.Name, m.Multiplexing, strings.Join(MieruMultiplexing, ", "))
	}
	if m.HandshakeMode != "" && !containsFold(MieruHandshakeModes, m.HandshakeMode) {
		return fmt.Errorf("node %q: mieru handshake mode %q, want one of %s", n.Name, m.HandshakeMode, strings.Join(MieruHandshakeModes, ", "))
	}
	if m.MTU != 0 && (m.MTU < 1280 || m.MTU > 1500) {
		return fmt.Errorf("node %q: mieru mtu %d, want 1280 to 1500", n.Name, m.MTU)
	}
	if m.TrafficPattern != "" {
		if err := checkMieruPattern(m.TrafficPattern); err != nil {
			return fmt.Errorf("node %q: mieru traffic pattern: %v", n.Name, err)
		}
	}
	return nil
}

// MieruServer is server as mieru takes it: an IP address without a zone,
// or a domain name in ASCII (an internationalized name in its punycode
// form, as mieru resolves no other). mieru refuses anything else, and
// with it the core's whole configuration.
func MieruServer(server string) (string, error) {
	if a, err := netip.ParseAddr(server); err == nil {
		if a.Zone() != "" {
			return "", fmt.Errorf("server %q: an address with a zone (%%%s) is not supported", server, a.Zone())
		}
		return a.String(), nil
	}
	ascii, err := mieruIDNA.ToASCII(strings.TrimSuffix(server, "."))
	if err != nil || !asciiDomain(ascii) {
		return "", fmt.Errorf("server %q is not a domain name or an IP address", server)
	}
	return ascii, nil
}

// mieruIDNA maps a name as a lookup does, keeping _ (asciiDomain checks
// the rest).
var mieruIDNA = idna.New(idna.MapForLookup(), idna.BidiRule(), idna.StrictDomainName(false))

// asciiDomain is what mieru (and Go's resolver) take as a domain name:
// labels of letters, digits, - and _, of 1 to 63 bytes, not starting or
// ending with -, at most 253 bytes in all, and not only digits (1.2.3.4.5).
func asciiDomain(s string) bool {
	if s == "" || len(s) > 253 {
		return false
	}
	letter := false
	for _, label := range strings.Split(s, ".") {
		if label == "" || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return false
		}
		for _, c := range []byte(label) {
			switch {
			case 'a' <= c && c <= 'z', 'A' <= c && c <= 'Z', c == '_':
				letter = true
			case '0' <= c && c <= '9':
			case c == '-':
				letter = true
			default:
				return false
			}
		}
	}
	return letter
}

func containsFold(list []string, s string) bool {
	for _, v := range list {
		if strings.EqualFold(v, s) {
			return true
		}
	}
	return false
}

// clashMieru reads mihomo's mieru proxy (type: mieru).
func clashMieru(n *Node, p ClashProxy) {
	n.Type = TypeMieru
	n.Username, n.Password = p.str("username"), p.str("password")
	if pr := p.str("port-range"); pr != "" {
		// mihomo takes a port or a range, not both: the range's first
		// port stands for the line where one port is shown.
		if lo, _, err := PortRange(pr); err == nil && n.Port == 0 {
			n.Port = lo
		}
		n.Ports = []string{pr}
	}
	n.Mieru = mieruOf(p.str("transport"), p.str("multiplexing"), p.str("handshake-mode"), p.str("traffic-pattern"), 0)
}

// mieruOf returns the settings, or nil when every one is the default.
func mieruOf(transport, multiplexing, handshake, pattern string, mtu int) *Mieru {
	m := &Mieru{Transport: strings.ToUpper(transport), Multiplexing: strings.ToUpper(multiplexing),
		HandshakeMode: strings.ToUpper(handshake), TrafficPattern: pattern, MTU: mtu}
	if m.Transport == "TCP" {
		m.Transport = ""
	}
	if m.Transport == "" && m.Multiplexing == "" && m.HandshakeMode == "" && m.TrafficPattern == "" && m.MTU == 0 {
		return nil
	}
	return m
}

// errNoMieru: this build has no mieru (built without the with_mieru tag),
// so what reads as a mieru line is refused rather than imported as one
// that never connects.
func errNoMieru(what string) error {
	return fmt.Errorf("%s: this build of Linker has no mieru support", what)
}

// parseMierus reads mieru's simple link (see ParseMierus) as one line:
// the first, for a link whose ports use both TCP and UDP.
func parseMierus(raw string) (*Node, error) {
	ns, err := ParseMierus(raw)
	if err != nil {
		return nil, err
	}
	return &ns[0], nil
}

// ParseMierus reads mieru's simple link, one server of one profile:
// mierus://user:pass@host?profile=name&port=8964&protocol=TCP&port=2000-2010&protocol=TCP
// &mtu=..&multiplexing=..&handshake-mode=..&traffic-pattern=..
// It is mieru's own format (mieru export with --simple, mieru import).
// A Linker line has one transport: ports over TCP and over UDP become a
// line each, TCP first, their names ending in the transport.
func ParseMierus(raw string) ([]Node, error) {
	if !MieruBuilt {
		return nil, errNoMieru("mierus link")
	}
	u, err := url.Parse(raw)
	if err != nil {
		return nil, fmt.Errorf("mierus link: not a valid URL")
	}
	base := Node{Type: TypeMieru, Server: u.Hostname()}
	if u.User != nil {
		base.Username = u.User.Username()
		base.Password, _ = u.User.Password()
	}
	q := u.Query()
	base.Name = firstNonEmpty(fragmentName(u), q.Get("profile"))
	ports, protocols := q["port"], q["protocol"]
	if len(ports) == 0 {
		return nil, fmt.Errorf("mierus link: no port")
	}
	if len(ports) != len(protocols) {
		return nil, fmt.Errorf("mierus link: every port needs its protocol")
	}
	mtu := 0
	if v := q.Get("mtu"); v != "" {
		if mtu, err = strconv.Atoi(v); err != nil {
			return nil, fmt.Errorf("mierus link: mtu %q is not a number", v)
		}
	}
	pattern := q.Get("traffic-pattern")
	if pattern != "" {
		// A + in base64 may arrive as a space.
		pattern = strings.ReplaceAll(pattern, " ", "+")
	}
	byTransport := map[string]*Node{}
	for i, p := range ports {
		tr := strings.ToUpper(protocols[i])
		if tr != "TCP" && tr != "UDP" {
			return nil, fmt.Errorf("mierus link: protocol %q, want TCP or UDP", protocols[i])
		}
		lo, hi, err := PortRange(p)
		if err != nil {
			return nil, fmt.Errorf("mierus link: %w", err)
		}
		n := byTransport[tr]
		if n == nil {
			n = new(Node)
			*n = base
			byTransport[tr] = n
		}
		if n.Port == 0 && lo == hi {
			n.Port = lo
			continue
		}
		n.Ports = append(n.Ports, p)
	}
	var out []Node
	for _, tr := range []string{"TCP", "UDP"} {
		n := byTransport[tr]
		if n == nil {
			continue
		}
		if n.Port == 0 {
			n.Port, _, _ = PortRange(n.Ports[0])
		}
		if n.Name == "" {
			n.Name = net.JoinHostPort(n.Server, strconv.Itoa(n.Port))
		}
		if len(byTransport) > 1 {
			n.Name += " " + tr
		}
		n.Mieru = mieruOf(tr, q.Get("multiplexing"), q.Get("handshake-mode"), pattern, mtu)
		out = append(out, *n)
	}
	return out, nil
}

func fragmentName(u *url.URL) string {
	if u.Fragment == "" {
		return ""
	}
	if s, err := url.PathUnescape(u.Fragment); err == nil {
		return strings.TrimSpace(s)
	}
	return strings.TrimSpace(u.Fragment)
}

// mieruShareURI writes the node as mieru's simple link (mierus://),
// which mieru, mihomo-based apps and Linker read.
func mieruShareURI(n Node) string {
	m := n.Mieru
	if m == nil {
		m = &Mieru{}
	}
	transport := firstNonEmpty(strings.ToUpper(m.Transport), "TCP")
	q := url.Values{}
	q.Set("profile", firstNonEmpty(n.Name, "linker"))
	if m.MTU != 0 {
		q.Set("mtu", strconv.Itoa(m.MTU))
	}
	if m.Multiplexing != "" {
		q.Set("multiplexing", strings.ToUpper(m.Multiplexing))
	}
	if m.HandshakeMode != "" {
		q.Set("handshake-mode", strings.ToUpper(m.HandshakeMode))
	}
	if m.TrafficPattern != "" {
		q.Set("traffic-pattern", m.TrafficPattern)
	}
	if !mieruPortCovered(n) {
		q.Add("port", strconv.Itoa(n.Port))
		q.Add("protocol", transport)
	}
	for _, p := range n.Ports {
		q.Add("port", p)
		q.Add("protocol", transport)
	}
	host := n.Server
	if strings.Contains(host, ":") {
		host = "[" + host + "]"
	}
	return "mierus://" + url.UserPassword(n.Username, n.Password).String() + "@" + host + "?" + q.Encode()
}

// mieruPortCovered reports whether the node's port is one of its port
// ranges, so it is not listed twice.
func mieruPortCovered(n Node) bool {
	for _, p := range n.Ports {
		if lo, hi, err := PortRange(p); err == nil && n.Port >= lo && n.Port <= hi {
			return true
		}
	}
	return false
}

// mieruClash writes mihomo's mieru proxy. mihomo takes one port or one
// range: a line with more ranges keeps the first that holds its port.
func mieruClash(n Node, p map[string]any) {
	p["type"] = "mieru"
	m := n.Mieru
	if m == nil {
		m = &Mieru{}
	}
	p["transport"] = firstNonEmpty(strings.ToUpper(m.Transport), "TCP")
	p["username"], p["password"] = n.Username, n.Password
	for _, pr := range n.Ports {
		if lo, hi, err := PortRange(pr); err == nil && lo < hi && n.Port >= lo && n.Port <= hi {
			delete(p, "port")
			p["port-range"] = fmt.Sprintf("%d-%d", lo, hi)
			break
		}
	}
	if m.Multiplexing != "" {
		p["multiplexing"] = strings.ToUpper(m.Multiplexing)
	}
	if m.HandshakeMode != "" {
		p["handshake-mode"] = strings.ToUpper(m.HandshakeMode)
	}
	if m.TrafficPattern != "" {
		p["traffic-pattern"] = m.TrafficPattern
	}
	// mieru carries UDP inside its sessions, over either transport.
	p["udp"] = true
}
