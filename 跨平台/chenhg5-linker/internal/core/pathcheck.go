package core

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"time"
)

// PathChecker is implemented by cores that can time one connection from
// their own process, past Linker or as an app's goes through it. On a
// phone that process is the VPN's: the app's own connections would go
// through the tunnel, and only the VPN's own go past it.
type PathChecker interface {
	CheckPath(ctx context.Context, req PathCheck) (PathTiming, error)
}

// PathCheck is one connection to time.
type PathCheck struct {
	// Addr is host:port, port 443. Past Linker the host may also be a
	// public IP address; through it, a public host name.
	Addr string `json:"addr"`
	// TLS: a TLS handshake after connecting, the certificate checked as a
	// browser would. Through Linker there always is one (it is how the
	// check knows the other end answered).
	TLS bool `json:"tls,omitempty"`
	// Through: the way an app's connection to Addr goes, by Linker's rules
	// to the line (or DIRECT) they choose. Otherwise past Linker: the
	// network's DNS server and the direct path, no rules, no line.
	Through bool `json:"through,omitempty"`
	// TimeoutMS bounds the whole connection (0: PathTimeout).
	TimeoutMS int `json:"timeout_ms,omitempty"`
}

// ErrTooOld: the core at the other end (an older Linker Helper or phone
// tunnel) does not offer a call this Linker makes.
var ErrTooOld = errors.New("this Linker core is too old for that; update Linker")

// PathTimeout is a path check's time limit unless it says otherwise.
const PathTimeout = 5 * time.Second

// PathTiming is how one connection went. A failed one has Error and the
// steps it finished.
type PathTiming struct {
	// DNSMS is the lookup of the host name (past Linker only; through it
	// the lookup is part of ConnectMS, as it is for apps).
	DNSMS     int `json:"dns_ms,omitempty"`
	ConnectMS int `json:"connect_ms,omitempty"`
	TLSMS     int `json:"tls_ms,omitempty"`
	// TotalMS is from the start to the connection being ready.
	TotalMS int `json:"total_ms,omitempty"`
	// Outbound is what Linker's rules chose (through Linker): DIRECT, a
	// line, or the line a group uses now.
	Outbound string `json:"outbound,omitempty"`
	Error    string `json:"error,omitempty"`
}

// ValidatePathCheck says whether req is one a core may make: port 443 and
// a public destination, so a check reaches nothing on the person's own
// network on anyone's behalf.
func ValidatePathCheck(req PathCheck) error {
	host, port, err := net.SplitHostPort(req.Addr)
	if err != nil || port != "443" {
		return errors.New("path check: host:443 only")
	}
	if req.TimeoutMS < 0 || req.TimeoutMS > 30000 {
		return errors.New("path check: timeout out of range")
	}
	if ip, err := netip.ParseAddr(host); err == nil {
		if req.Through {
			return errors.New("path check: through Linker, a host name")
		}
		if !PublicAddr(ip) {
			return errors.New("path check: a public address")
		}
		return nil
	}
	return ValidateProbeURL("https://" + net.JoinHostPort(host, port))
}

// PublicAddr reports whether ip is a public unicast address.
func PublicAddr(ip netip.Addr) bool {
	ip = ip.Unmap()
	return ip.IsGlobalUnicast() && !ip.IsPrivate() && !ip.IsLoopback() && !ip.IsLinkLocalUnicast() &&
		!netip.MustParsePrefix("100.64.0.0/10").Contains(ip) && !netip.MustParsePrefix("198.18.0.0/15").Contains(ip)
}

// PathDeadline is req's time limit.
func PathDeadline(req PathCheck) time.Duration {
	if req.TimeoutMS > 0 {
		return time.Duration(req.TimeoutMS) * time.Millisecond
	}
	return PathTimeout
}

// Millis rounds d to whole milliseconds, at least 1 for a step that took
// any time (0 reads as "not measured").
func Millis(d time.Duration) int {
	if d <= 0 {
		return 0
	}
	return max(1, int(d.Milliseconds()))
}
