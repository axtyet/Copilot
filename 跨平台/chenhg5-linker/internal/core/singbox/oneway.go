package singbox

import (
	"fmt"
	"net/netip"
	"strings"

	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
)

// In router mode (profile gateway) Linker may be a second router beside the
// main one. When the main router forwards a port to a LAN server whose
// gateway is Linker, the connection reaches the server without passing
// Linker and only the replies come through here. The kernel takes the first
// of them (an ACK without a SYN) for a new connection, sing-tun redirects
// it to the core, and as nothing there knows the connection, the server
// gets a reset (#635).
//
// So Linker keeps a small nftables table of its own beside sing-tun's while
// the core runs in router mode. TCP from the LAN that starts without a SYN
// is left to the kernel, which forwards it as if Linker were off. New
// connections are captured as before.

// oneWayTable is the table's name.
const oneWayTable = "linker-gateway"

// oneWay is what the table is made from.
type oneWay struct {
	interfaces []string
	// fake4 and fake6 are where fake IPs come from: only the core can
	// reach those, so nothing changes for them.
	fake4, fake6 netip.Prefix
	mark, mask   uint32 // sing-tun's mark for what it leaves alone, and the bits its marks use
}

// oneWayOf reads it from a config; ok is false outside router mode.
func oneWayOf(opts option.Options) (w oneWay, ok bool) {
	for _, in := range opts.Inbounds {
		t, isTUN := in.Options.(*option.TunInboundOptions)
		if in.Type != C.TypeTun || !isTUN || !t.AutoRedirect || len(t.IncludeInterface) == 0 {
			continue
		}
		or := func(mark option.FwMark, def uint32) uint32 {
			if mark != 0 {
				return uint32(mark)
			}
			return def
		}
		w.interfaces = t.IncludeInterface
		w.mark = or(t.AutoRedirectOutputMark, tun.DefaultAutoRedirectOutputMark)
		w.mask = w.mark | or(t.AutoRedirectInputMark, tun.DefaultAutoRedirectInputMark) | or(t.AutoRedirectResetMark, tun.DefaultAutoRedirectResetMark)
		ok = true
		break
	}
	if !ok || opts.DNS == nil {
		return w, ok
	}
	for _, s := range opts.DNS.Servers {
		if f, isFake := s.Options.(*option.FakeIPDNSServerOptions); isFake {
			if f.Inet4Range != nil {
				w.fake4 = netip.Prefix(*f.Inet4Range)
			}
			if f.Inet6Range != nil {
				w.fake6 = netip.Prefix(*f.Inet6Range)
			}
		}
	}
	return w, ok
}

// rules is the table as nft reads it, replacing one a crash left behind.
//
// The first chain runs before sing-tun's (dstnat - 1 and later) and gives
// the connection sing-tun's own mark for "leave alone", so it is not handed
// to the core to judge. The second maps it to its own address, that is to
// nothing: a connection has one such mapping, so sing-tun's redirect
// (dstnat + 1 or + 2) no longer applies. Kernels without nft_queue need
// that one, as sing-tun does not look at the mark there.
func (w oneWay) rules() (string, error) {
	names := make([]string, 0, len(w.interfaces))
	for _, n := range w.interfaces {
		// The names come from the profile; nft reads quotes and "*" (any
		// ending) in them.
		if n == "" || strings.ContainsAny(n, "\"\\*") || strings.ContainsFunc(n, func(r rune) bool { return r <= ' ' || r > '~' }) {
			return "", fmt.Errorf("interface name %q", n)
		}
		names = append(names, `"`+n+`"`)
	}
	lan := "iifname { " + strings.Join(names, ", ") + " }"
	except := func(family string, fake netip.Prefix) string {
		if !fake.IsValid() {
			return ""
		}
		return family + " daddr != " + fake.Masked().String() + " "
	}
	var b strings.Builder
	fmt.Fprintf(&b, "table inet %[1]s\ndelete table inet %[1]s\ntable inet %[1]s {\n", oneWayTable)
	b.WriteString("\tchain oneway {\n\t\ttype filter hook prerouting priority dstnat - 10; policy accept;\n")
	mark := fmt.Sprintf("ct mark set ct mark & 0x%08x | 0x%08x", ^w.mask, w.mark)
	fmt.Fprintf(&b, "\t\t%s meta nfproto ipv4 %smeta l4proto tcp ct state new tcp flags & syn == 0 counter %s\n", lan, except("ip", w.fake4), mark)
	fmt.Fprintf(&b, "\t\t%s meta nfproto ipv6 %smeta l4proto tcp ct state new tcp flags & syn == 0 counter %s\n", lan, except("ip6", w.fake6), mark)
	b.WriteString("\t}\n\tchain keep {\n\t\ttype nat hook prerouting priority dstnat; policy accept;\n")
	marked := fmt.Sprintf("meta l4proto tcp ct mark & 0x%08x == 0x%08x", w.mask, w.mark)
	fmt.Fprintf(&b, "\t\t%s %s dnat ip to ip daddr\n\t\t%s %s dnat ip6 to ip6 daddr\n\t}\n}\n", lan, marked, lan, marked)
	return b.String(), nil
}
