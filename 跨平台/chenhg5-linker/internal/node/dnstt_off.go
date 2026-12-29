//go:build !with_dnstt

package node

// DNSTTBuilt reports whether this build runs lines over a DNS tunnel (the
// with_dnstt tag). Without it, slipnet:// links are refused at import;
// such lines already in a profile refuse connections.
const DNSTTBuilt = false
