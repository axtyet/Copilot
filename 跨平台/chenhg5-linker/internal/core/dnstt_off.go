//go:build !with_dnstt

package core

// DNSTTBuilt: this build runs TypeDNSTT lines (the with_dnstt tag).
const DNSTTBuilt = false

var dnsttFeature []string
