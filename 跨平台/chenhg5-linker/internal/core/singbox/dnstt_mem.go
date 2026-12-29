//go:build with_dnstt && !with_low_memory

package singbox

// Desktop and Android: dnstt's buffer sizes.
const (
	dnsttMaxStreamBuffer  = 0
	dnsttMaxReceiveBuffer = 0
)
