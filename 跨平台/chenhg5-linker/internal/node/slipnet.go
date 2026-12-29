package node

import (
	"encoding/base64"
	"errors"
	"fmt"
	"net"
	"strconv"
	"strings"
)

// SlipNet (an Android and desktop client for DNS tunnels) shares a profile
// as slipnet://, then base64 of fields separated by "|". Linker reads the
// fields of a DNSTT profile; the others are SlipNet's own settings (its
// local port, congestion control, NoizDNS and VayDNS options, ...). This is
// Linker's own reading of the format, which SlipNet does not document.
const (
	slipnetType      = 1
	slipnetName      = 2
	slipnetDomain    = 3
	slipnetResolvers = 4
	slipnetKey       = 11
	slipnetSOCKSUser = 12
	slipnetSOCKSPass = 13
	slipnetSSHUser   = 15
	slipnetSSHPass   = 16
	slipnetSSHPort   = 17
	slipnetSSHHost   = 19
	slipnetDoHURL    = 21
	slipnetDNSType   = 22
	// A profile has at least this many fields.
	slipnetMinFields = 12
)

// errSlipNet names a link that is not a SlipNet profile Linker reads,
// without repeating it (it carries keys and passwords).
var errSlipNet = errors.New("slipnet link: not a SlipNet profile (base64 of fields separated by |)")

// parseSlipNet reads a slipnet:// DNSTT profile: type dnstt is a SOCKS5
// line over the tunnel, dnstt_ssh an SSH line. Of several resolvers the
// first is used.
func parseSlipNet(raw string) (*Node, error) {
	if !DNSTTBuilt {
		return nil, errors.New("slipnet link: this build of Linker has no DNS tunnel (dnstt) support")
	}
	_, payload, _ := strings.Cut(raw, "://")
	payload = strings.Join(strings.Fields(payload), "")
	var data []byte
	for _, enc := range []*base64.Encoding{base64.StdEncoding, base64.RawStdEncoding, base64.URLEncoding, base64.RawURLEncoding} {
		if b, err := enc.DecodeString(payload); err == nil {
			data = b
			break
		}
	}
	if data == nil {
		return nil, errSlipNet
	}
	f := strings.Split(string(data), "|")
	if len(f) < slipnetMinFields {
		return nil, errSlipNet
	}
	field := func(i int) string {
		if i < len(f) {
			return strings.TrimSpace(f[i])
		}
		return ""
	}
	n := &Node{Name: field(slipnetName)}
	switch typ := field(slipnetType); typ {
	case "dnstt":
		// The tunnel's server forwards to a SOCKS5 server.
		n.Type, n.Server, n.Port = TypeSOCKS, "127.0.0.1", 1080
		n.Username, n.Password = field(slipnetSOCKSUser), field(slipnetSOCKSPass)
	case "dnstt_ssh":
		n.Type, n.Server, n.Port = TypeSSH, "127.0.0.1", 22
		if h := field(slipnetSSHHost); h != "" {
			n.Server = h
		}
		if p, err := strconv.Atoi(field(slipnetSSHPort)); err == nil && p > 0 && p < 65536 {
			n.Port = p
		}
		n.Username, n.Password = field(slipnetSSHUser), field(slipnetSSHPass)
	default:
		if !schemeLike(typ) {
			typ = "?"
		}
		return nil, fmt.Errorf("slipnet link: %s profiles are not supported (Linker runs DNSTT: dnstt and dnstt_ssh)", typ)
	}
	resolver, err := slipnetResolver(field(slipnetDNSType), field(slipnetResolvers), field(slipnetDoHURL))
	if err != nil {
		return nil, err
	}
	n.DNSTT = &DNSTT{Domain: field(slipnetDomain), PublicKey: strings.ToLower(field(slipnetKey)), Resolver: resolver}
	if n.Name == "" {
		n.Name = n.DNSTT.Domain
	}
	return n, nil
}

// slipnetResolver is the resolver of a profile: its DoH URL, or the first
// of its resolvers (host, host:port or host:port:..., or [v6]:port) over
// UDP, TCP or TLS.
func slipnetResolver(transport, resolvers, doh string) (string, error) {
	if transport == "https" || transport == "doh" {
		if !strings.HasPrefix(doh, "https://") {
			return "", errors.New("slipnet link: a DoH profile without its https:// URL")
		}
		return doh, nil
	}
	scheme := "udp"
	switch transport {
	case "", "udp":
	case "tcp":
		scheme = "tcp"
	case "tls", "dot":
		scheme = "tls"
	default:
		if !schemeLike(transport) {
			transport = "?"
		}
		return "", fmt.Errorf("slipnet link: DNS transport %q is not supported (udp, tcp, tls or https are)", transport)
	}
	var first string
	for _, r := range strings.Split(resolvers, ",") {
		if r = strings.TrimSpace(r); r != "" {
			first = r
			break
		}
	}
	if first == "" {
		return "system", nil
	}
	var host, port string
	if strings.HasPrefix(first, "[") {
		end := strings.IndexByte(first, ']')
		if end < 0 {
			return "", errors.New("slipnet link: a resolver address is not valid")
		}
		host, port = first[1:end], strings.TrimPrefix(first[end+1:], ":")
		port, _, _ = strings.Cut(port, ":")
	} else if strings.Count(first, ":") > 2 {
		host = first // a bare IPv6 address
	} else {
		host, port, _ = strings.Cut(first, ":")
		port, _, _ = strings.Cut(port, ":")
	}
	if host == "" {
		return "", errors.New("slipnet link: a resolver address is not valid")
	}
	if port == "" {
		if scheme == "tls" {
			port = "853"
		} else {
			port = "53"
		}
	}
	if p, err := strconv.Atoi(port); err != nil || p < 1 || p > 65535 {
		return "", errors.New("slipnet link: a resolver port is not valid")
	}
	return scheme + "://" + net.JoinHostPort(host, port), nil
}
