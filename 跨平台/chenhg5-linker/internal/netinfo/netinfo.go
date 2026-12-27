// Package netinfo tells which network this computer is on: the
// default-route interface and its addresses, the gateway and its MAC, the
// interface type and, when the OS reveals it, the Wi-Fi name (SSID).
//
// Network policies (switch mode or line by network) and SUBNET rules both
// match against a Snapshot with Match. macOS 14 and later hide the Wi-Fi
// name from programs without Location permission, so a Snapshot can know
// it is on Wi-Fi without knowing which one (SSIDHidden); the gateway's MAC
// needs no permission and identifies a router just as well.
package netinfo

import (
	"fmt"
	"net/netip"
	"slices"
	"strings"
)

// Interface types.
const (
	TypeWiFi     = "wifi"
	TypeEthernet = "ethernet"
	TypeOther    = "other"
)

// Snapshot is the network this computer is on now. The zero value means
// offline (no default route).
type Snapshot struct {
	Interface string         `json:"interface,omitempty"`  // default-route interface, e.g. "en0"
	Type      string         `json:"type,omitempty"`       // TypeWiFi, TypeEthernet, TypeOther or "" (unknown)
	Addrs     []netip.Prefix `json:"addrs,omitempty"`      // that interface's addresses with their prefix
	Gateway   netip.Addr     `json:"gateway,omitzero"`     // default gateway; invalid when unknown
	RouterMAC string         `json:"router_mac,omitempty"` // gateway's MAC, lowercase aa:bb:cc:dd:ee:ff; "" if unknown
	SSID      string         `json:"ssid,omitempty"`       // Wi-Fi name; "" if not Wi-Fi or not readable
	// SSIDHidden: on Wi-Fi, but the OS does not reveal the name (no
	// Location permission).
	SSIDHidden bool `json:"ssid_hidden,omitempty"`
}

// Online reports whether there is a default route.
func (s Snapshot) Online() bool { return s.Interface != "" }

// Fingerprint is a stable key for the network: it changes when the
// network changes and stays the same while it does not.
func (s Snapshot) Fingerprint() string {
	addrs := make([]string, len(s.Addrs))
	for i, a := range s.Addrs {
		addrs[i] = a.String()
	}
	slices.Sort(addrs)
	gw := ""
	if s.Gateway.IsValid() {
		gw = s.Gateway.String()
	}
	return strings.Join([]string{s.Interface, s.Type, gw, s.RouterMAC, s.SSID, fmt.Sprint(s.SSIDHidden), strings.Join(addrs, ",")}, "|")
}

// GlobalIPv6 reports whether the interface has a global IPv6 address: one
// that reaches the internet, not link-local or a unique local (fc00::/7)
// address. A network without one has no IPv6 internet.
func (s Snapshot) GlobalIPv6() bool {
	for _, p := range s.Addrs {
		a := p.Addr()
		if a.Is6() && !a.Is4In6() && a.IsGlobalUnicast() && !a.IsPrivate() {
			return true
		}
	}
	return false
}

// InPrefix reports whether any local address is inside p.
func (s Snapshot) InPrefix(p netip.Prefix) bool {
	for _, a := range s.Addrs {
		if p.Contains(a.Addr()) {
			return true
		}
	}
	return false
}

// Result is the outcome of a network condition: some conditions cannot be
// decided when the OS withholds what they need (a hidden SSID, an unknown
// gateway).
type Result int

const (
	NoMatch Result = iota
	Match
	Unknown
)

func (r Result) String() string {
	switch r {
	case Match:
		return "match"
	case Unknown:
		return "unknown"
	}
	return "no-match"
}

// Matcher is a network condition: any listed item matching means the
// network matches. An empty Matcher matches nothing.
type Matcher struct {
	SSID    []string       `yaml:"ssid,omitempty" json:"ssid,omitempty"`       // Wi-Fi names; * and ? are wildcards
	Router  []string       `yaml:"router,omitempty" json:"router,omitempty"`   // gateway MACs
	Gateway []netip.Addr   `yaml:"gateway,omitempty" json:"gateway,omitempty"` // gateway IPs (Surge's ROUTER)
	CIDR    []netip.Prefix `yaml:"cidr,omitempty" json:"cidr,omitempty"`       // a local address is inside
	Type    []string       `yaml:"type,omitempty" json:"type,omitempty"`       // wifi, ethernet, other
	// Unknown keeps keys this version does not know, so saving a profile
	// written by a newer Linker does not drop them.
	Unknown map[string]any `yaml:",inline" json:"-"`
}

// Empty reports whether m has no conditions.
func (m Matcher) Empty() bool {
	return len(m.SSID)+len(m.Router)+len(m.Gateway)+len(m.CIDR)+len(m.Type) == 0
}

// Validate checks the values: MACs and types must be well formed.
func (m Matcher) Validate() error {
	for _, r := range m.Router {
		if _, ok := NormalizeMAC(r); !ok {
			return fmt.Errorf("router %q is not a MAC address like aa:bb:cc:dd:ee:ff", r)
		}
	}
	for _, t := range m.Type {
		if t != TypeWiFi && t != TypeEthernet && t != TypeOther {
			return fmt.Errorf("type %q: use wifi, ethernet or other", t)
		}
	}
	for _, s := range m.SSID {
		if s == "" {
			return fmt.Errorf("empty ssid")
		}
	}
	return nil
}

// Eval tells whether s is one of m's networks: Match when any condition
// matches; otherwise Unknown when some condition could not be decided;
// otherwise NoMatch. Callers that only act on certainty treat Unknown as
// NoMatch; a NOT must not turn Unknown into Match.
func (m Matcher) Eval(s Snapshot) Result {
	out := NoMatch
	for _, r := range []Result{m.evalSSID(s), m.evalRouter(s), m.evalGateway(s), m.evalCIDR(s), m.evalType(s)} {
		if r == Match {
			return Match
		}
		if r == Unknown {
			out = Unknown
		}
	}
	return out
}

func (m Matcher) evalSSID(s Snapshot) Result {
	if len(m.SSID) == 0 {
		return NoMatch
	}
	return MatchSSID(s, m.SSID...)
}

func (m Matcher) evalRouter(s Snapshot) Result {
	if len(m.Router) == 0 {
		return NoMatch
	}
	return MatchRouter(s, m.Router...)
}

func (m Matcher) evalGateway(s Snapshot) Result {
	if len(m.Gateway) == 0 {
		return NoMatch
	}
	return MatchGateway(s, m.Gateway...)
}

func (m Matcher) evalCIDR(s Snapshot) Result {
	if len(m.CIDR) == 0 {
		return NoMatch
	}
	return MatchCIDR(s, m.CIDR...)
}

func (m Matcher) evalType(s Snapshot) Result {
	if len(m.Type) == 0 {
		return NoMatch
	}
	return MatchType(s, m.Type...)
}

// MatchSSID matches the Wi-Fi name against patterns (* and ? wildcards,
// case-sensitive like SSIDs). Unknown when on Wi-Fi with a hidden name.
func MatchSSID(s Snapshot, patterns ...string) Result {
	if s.SSID == "" {
		if s.SSIDHidden {
			return Unknown
		}
		return NoMatch
	}
	for _, p := range patterns {
		if glob(p, s.SSID) {
			return Match
		}
	}
	return NoMatch
}

// MatchRouter matches the gateway's MAC. Unknown when there is a gateway
// but its MAC could not be read.
func MatchRouter(s Snapshot, macs ...string) Result {
	if s.RouterMAC == "" {
		if s.Gateway.IsValid() {
			return Unknown
		}
		return NoMatch
	}
	for _, m := range macs {
		if n, ok := NormalizeMAC(m); ok && n == s.RouterMAC {
			return Match
		}
	}
	return NoMatch
}

// MatchGateway matches the gateway's IP. Unknown when online but the
// gateway could not be read.
func MatchGateway(s Snapshot, ips ...netip.Addr) Result {
	if !s.Gateway.IsValid() {
		if s.Online() {
			return Unknown
		}
		return NoMatch
	}
	for _, ip := range ips {
		if ip.Unmap() == s.Gateway.Unmap() {
			return Match
		}
	}
	return NoMatch
}

// MatchCIDR matches when a local address of the default-route interface
// is inside one of the prefixes.
func MatchCIDR(s Snapshot, prefixes ...netip.Prefix) Result {
	for _, p := range prefixes {
		if s.InPrefix(p) {
			return Match
		}
	}
	return NoMatch
}

// MatchType matches the interface type. Unknown when online but the type
// could not be told.
func MatchType(s Snapshot, types ...string) Result {
	if s.Type == "" {
		if s.Online() {
			return Unknown
		}
		return NoMatch
	}
	if slices.Contains(types, s.Type) {
		return Match
	}
	return NoMatch
}

// NormalizeMAC turns "AA-BB-CC-D-E-F" or "aa:bb:cc:0d:0e:0f" into
// "aa:bb:cc:0d:0e:0f" (macOS arp drops leading zeros, Windows uses dashes).
func NormalizeMAC(s string) (string, bool) {
	parts := strings.FieldsFunc(strings.TrimSpace(s), func(r rune) bool { return r == ':' || r == '-' })
	if len(parts) != 6 {
		return "", false
	}
	out := make([]string, 6)
	for i, p := range parts {
		if len(p) == 0 || len(p) > 2 {
			return "", false
		}
		for _, c := range strings.ToLower(p) {
			if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
				return "", false
			}
		}
		if len(p) == 1 {
			p = "0" + p
		}
		out[i] = strings.ToLower(p)
	}
	return strings.Join(out, ":"), true
}

// glob matches name against pattern with * (any run) and ? (one
// character), by runes so names in any script work.
func glob(pattern, name string) bool {
	p, n := []rune(pattern), []rune(name)
	pi, ni, star, mark := 0, 0, -1, 0
	for ni < len(n) {
		switch {
		case pi < len(p) && (p[pi] == '?' || p[pi] == n[ni]):
			pi++
			ni++
		case pi < len(p) && p[pi] == '*':
			star, mark = pi, ni
			pi++
		case star >= 0:
			pi = star + 1
			mark++
			ni = mark
		default:
			return false
		}
	}
	for pi < len(p) && p[pi] == '*' {
		pi++
	}
	return pi == len(p)
}
