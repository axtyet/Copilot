//go:build !darwin

package daemon

// tunDNSListen: elsewhere DNS queries enter the TUN interface as they are.
const tunDNSListen = ""
