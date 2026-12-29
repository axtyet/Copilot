package singbox

// dnsttOptions is a DNSTT tunnel: the queries go to the DNS server tagged
// resolver, and every connection is one stream to what the tunnel's
// server forwards to. The line that runs over the tunnel (SOCKS5, SSH,
// Shadowsocks) dials through this outbound (detour); the destination of
// a connection is that line's business, not this outbound's.
type dnsttOptions struct {
	Domain    string `json:"domain"`
	PublicKey string `json:"public_key"`
	Resolver  string `json:"resolver"`
}
