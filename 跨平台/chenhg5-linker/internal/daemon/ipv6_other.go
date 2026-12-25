//go:build !linux

package daemon

// hasIPv6: macOS and Windows always have the IPv6 stack.
func hasIPv6() bool { return true }
