package killswitch

import (
	"net"
	"net/netip"
)

// InterfaceWith returns the name of the interface holding addr, "" if
// none: how the Helper finds the TUN the core made, from its address.
func InterfaceWith(addr netip.Addr) string {
	ifs, err := net.Interfaces()
	if err != nil {
		return ""
	}
	for _, i := range ifs {
		addrs, err := i.Addrs()
		if err != nil {
			continue
		}
		for _, a := range addrs {
			if n, ok := a.(*net.IPNet); ok {
				if ip, ok := netip.AddrFromSlice(n.IP); ok && ip.Unmap() == addr.Unmap() {
					return i.Name
				}
			}
		}
	}
	return ""
}
