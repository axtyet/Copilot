package daemon

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/netip"
	"slices"
	"syscall"
	"time"

	"github.com/chenhg5/linker/internal/compile"
	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/profile"
)

// A subscription's rule lists are fetched from addresses its provider
// chose. profile.Resolve takes only lists whose address looks public;
// the client for them also checks, as it connects, the address a name
// resolved to, and every redirect: a provider's name or redirect must not
// reach this computer or its network. Lists the person added are fetched
// as before, so a list on the LAN keeps working.

// providerSets are the names of the rule lists of p that come only from
// subscriptions' rules and groups (not the profile's own). Callers hold
// s.mu.
func (s *Service) providerSets(p *profile.Profile) map[string]bool {
	own := map[string]bool{}
	for _, rs := range p.DownloadRuleSets() {
		own[rs.Name] = true
	}
	out := map[string]bool{}
	for _, rs := range s.subSets {
		if !own[rs.Name] {
			out[rs.Name] = true
		}
	}
	return out
}

// downloadList fetches a rule list: a provider's only directly, through
// the client that refuses private addresses (not through Linker's proxy,
// where the core would connect to the address, unchecked); the person's
// directly, then through Linker's proxy.
func (s *Service) downloadList(ctx context.Context, u string, provider bool) ([]byte, error) {
	if provider {
		body, err := s.download(ctx, u, s.publicClient())
		if via := s.viaLinker(); errors.Is(err, errNoRealAddr) && via != nil {
			// Enhanced mode, and the core cannot say the real address (a
			// Linker Helper from before it can): through Linker's proxy,
			// where the core resolves the name. The address and each
			// redirect were checked; what the name resolves to is not.
			body, err = s.download(ctx, u, s.publicRedirects(via))
		}
		return body, err
	}
	return s.downloadAny(ctx, u)
}

// publicClient is the client for providers' rule lists. In tests that
// give Linker a client of their own (not an *http.Transport), redirects
// are still checked.
func (s *Service) publicClient() *http.Client {
	s.pubOnce.Do(func() {
		c := *s.http
		tr, ok := c.Transport.(*http.Transport)
		if c.Transport == nil {
			tr, ok = http.DefaultTransport.(*http.Transport), true
		}
		if ok {
			tr = tr.Clone()
			tr.Proxy = nil // a proxy would connect for us, unchecked
			tr.DialContext = s.publicDial
			c.Transport = tr
		}
		s.pub = s.publicRedirects(&c)
	})
	return s.pub
}

// publicRedirects is c following only redirects to public http(s)
// addresses, never from https to http.
func (s *Service) publicRedirects(c *http.Client) *http.Client {
	cc := noDowngrade(c)
	next := cc.CheckRedirect
	cc.CheckRedirect = func(req *http.Request, via []*http.Request) error {
		if !profile.PublicListURL(req.URL.String()) {
			return errors.New("redirected to an address that is not public")
		}
		return next(req, via)
	}
	return cc
}

// providerLookup is how a provider list's host is resolved (tests
// replace it).
var providerLookup = func(ctx context.Context, host string) ([]netip.Addr, error) {
	return net.DefaultResolver.LookupNetIP(ctx, "ip", host)
}

// publicDial connects to a provider list's address: the host resolved,
// only public addresses kept, each tried in turn (and checked again as
// the connection is made, publicDialControl).
func (s *Service) publicDial(ctx context.Context, network, address string) (net.Conn, error) {
	host, port, err := net.SplitHostPort(address)
	if err != nil {
		return nil, err
	}
	addrs, err := s.providerAddrs(ctx, host)
	if err != nil {
		return nil, err
	}
	d := &net.Dialer{Timeout: 30 * time.Second, KeepAlive: 30 * time.Second, Control: publicDialControl}
	var last error
	for _, a := range addrs {
		c, err := d.DialContext(ctx, network, net.JoinHostPort(a.String(), port))
		if err == nil {
			return c, nil
		}
		last = err
	}
	return nil, last
}

// providerAddrs are host's public addresses. In enhanced mode the system
// answers with the core's fake addresses: then the core's direct DNS
// server (no rules, no fake IPs) is asked for the real ones, which are
// checked like any other. An address that is not public is refused:
// when none is left, the download fails.
func (s *Service) providerAddrs(ctx context.Context, host string) ([]netip.Addr, error) {
	var addrs []netip.Addr
	if a, err := netip.ParseAddr(host); err == nil {
		addrs = []netip.Addr{a}
	} else {
		if addrs, err = providerLookup(ctx, host); err != nil {
			return nil, err
		}
		if slices.ContainsFunc(addrs, func(a netip.Addr) bool { return fakeV4.Contains(a.Unmap()) || fakeV6.Contains(a) }) {
			dl, ok := s.core.(core.DirectLookup)
			if !ok {
				return nil, errNoRealAddr
			}
			if addrs, err = dl.LookupDirect(ctx, host); err != nil {
				return nil, fmt.Errorf("%w: %v", errNoRealAddr, err)
			}
		}
	}
	var out []netip.Addr
	for _, a := range addrs {
		if publicAddr(a) {
			out = append(out, a.Unmap())
		}
	}
	if len(out) == 0 {
		return nil, errNotPublic
	}
	return out, nil
}

var (
	errNotPublic  = errors.New("the list's address is on this computer or its network")
	errNoRealAddr = errors.New("the list's name resolved to an enhanced mode address and the core cannot say the real one")
)

// publicDialControl refuses a connection to an address that is not
// public (publicAddr).
func publicDialControl(_, address string, _ syscall.RawConn) error {
	ap, err := netip.ParseAddrPort(address)
	if err != nil {
		return fmt.Errorf("address %q: %w", address, err)
	}
	if !publicAddr(ap.Addr()) {
		return errNotPublic
	}
	return nil
}

// fakeV4 are the core's fake addresses (enhanced mode): a connection
// to one goes through the core, which would connect for us, unchecked.
var (
	fakeV4 = netip.MustParsePrefix(compile.FakeIPv4)
	fakeV6 = netip.MustParsePrefix(compile.FakeIPv6)
)

// publicAddr says whether a list may be fetched from a.
func publicAddr(a netip.Addr) bool {
	return profile.PublicAddr(a) && !fakeV4.Contains(a.Unmap())
}
