package ruleset

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/netip"
)

// ASNPrefixes validates an ASN source rule set and returns its IP ranges. Keep
// this stricter than a general rule set: neither offline explain nor routing
// should accept domain or protocol conditions as IP ownership data.
func ASNPrefixes(data []byte) ([]netip.Prefix, error) {
	var src struct {
		Version int `json:"version"`
		Rules   []struct {
			IPs []string `json:"ip_cidr"`
		} `json:"rules"`
	}
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&src); err != nil {
		return nil, fmt.Errorf("ASN rule set: %w", err)
	}
	var extra any
	if err := dec.Decode(&extra); err != io.EOF {
		return nil, fmt.Errorf("ASN rule set has trailing or invalid JSON")
	}
	if src.Version != 2 && src.Version != 3 && src.Version != 4 {
		return nil, fmt.Errorf("unsupported ASN rule-set version %d", src.Version)
	}
	var prefixes []netip.Prefix
	for _, r := range src.Rules {
		for _, ip := range r.IPs {
			p, err := netip.ParsePrefix(ip)
			if err != nil {
				return nil, fmt.Errorf("ASN rule set: invalid prefix %q", ip)
			}
			prefixes = append(prefixes, p.Masked())
		}
	}
	if len(prefixes) == 0 {
		return nil, fmt.Errorf("ASN rule set has no IP ranges")
	}
	return prefixes, nil
}
