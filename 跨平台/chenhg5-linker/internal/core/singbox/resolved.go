package singbox

import (
	"context"
	"net"
	"net/netip"
	"strings"
	"time"

	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
)

// In router mode (profile gateway) the TUN takes only the LAN's traffic
// (include_interface). sing-tun still tells systemd-resolved to send every
// lookup of this computer to the TUN's DNS server (resolvectl domain ~.):
// its own programs then got fake IPs their connections never reach (#632).
//
// dns_mode "disabled" would stop that, but also the nftables rule that
// brings in the DNS queries LAN devices send to the router's own address,
// so devices with the router as their DNS server would get no answer.
// Instead the interface's resolved settings are taken back once sing-tun
// has made them.

const (
	resolvedPoll = 100 * time.Millisecond
	resolvedWait = 2 * time.Minute // resolved may still be starting at boot
)

// resolvectl runs the command and gives its output.
type resolvectl func(ctx context.Context, args ...string) (string, error)

// lanOnlyTUN is the IPv4 address of a TUN that does not take this
// computer's own traffic; invalid without one.
func lanOnlyTUN(opts option.Options) netip.Addr {
	for _, in := range opts.Inbounds {
		if in.Type != C.TypeTun {
			continue
		}
		tun, ok := in.Options.(*option.TunInboundOptions)
		if !ok || len(tun.IncludeInterface) == 0 {
			continue
		}
		for _, p := range tun.Address {
			if p.Addr().Is4() {
				return p.Addr()
			}
		}
	}
	return netip.Addr{}
}

// keepHostDNS takes back what sing-tun sets in systemd-resolved for the
// TUN with this address. sing-tun sets it in the background after the
// start, the DNS server last: that is what is waited for.
func keepHostDNS(ctx context.Context, run resolvectl, addr netip.Addr, iface func(netip.Addr) string) bool {
	ctx, cancel := context.WithTimeout(ctx, resolvedWait)
	defer cancel()
	server := addr.Next().String() // sing-tun's own choice (Inet4DNSAddress)
	tick := time.NewTicker(resolvedPoll)
	defer tick.Stop()
	for {
		if name := iface(addr); name != "" {
			// "Link 3 (tun0): 172.19.0.2 fdfe:dcba:9876::2"
			out, err := run(ctx, "dns", name)
			if _, servers, ok := strings.Cut(out, "): "); err == nil && ok && strings.Contains(" "+strings.Join(strings.Fields(servers), " ")+" ", " "+server+" ") {
				if _, err := run(ctx, "revert", name); err == nil {
					// Fake IPs answered meanwhile.
					_, _ = run(ctx, "flush-caches")
					return true
				}
			}
		}
		select {
		case <-ctx.Done():
			return false
		case <-tick.C:
		}
	}
}

// interfaceWith is the name of the interface with this address.
func interfaceWith(addr netip.Addr) string {
	ifs, err := net.Interfaces()
	if err != nil {
		return ""
	}
	for _, i := range ifs {
		addrs, _ := i.Addrs()
		for _, a := range addrs {
			if n, ok := a.(*net.IPNet); ok {
				if ip, ok := netip.AddrFromSlice(n.IP); ok && ip.Unmap() == addr {
					return i.Name
				}
			}
		}
	}
	return ""
}
