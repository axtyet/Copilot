//go:build with_dnstt && with_low_memory

package singbox

// The iOS Packet Tunnel (with_low_memory, ~50 MiB): the tunnel's smux
// buffers are capped. dnstt lets each stream buffer 1 MiB, and smux each
// session 4 MiB; a tunnel of a few Mbit/s needs far less.
const (
	dnsttMaxStreamBuffer  = 128 << 10
	dnsttMaxReceiveBuffer = 512 << 10
)
