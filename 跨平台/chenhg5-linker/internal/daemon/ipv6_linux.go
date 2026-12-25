package daemon

import "os"

// hasIPv6 reports whether this system has IPv6 at all (a kernel booted
// with ipv6.disable=1, or a sandbox, has no /proc/net/if_inet6). Enhanced
// mode then gives its interface an IPv4 address only.
func hasIPv6() bool {
	_, err := os.Stat("/proc/net/if_inet6")
	return err == nil
}
