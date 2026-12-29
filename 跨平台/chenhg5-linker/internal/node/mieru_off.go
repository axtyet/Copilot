//go:build !with_mieru

package node

// MieruBuilt reports whether this build runs mieru lines (the with_mieru
// tag). Without it, mieru links and Clash or sing-box mieru lines are
// refused at import; such lines already in a profile refuse connections.
const MieruBuilt = false

// checkMieruPattern: without mieru a pattern cannot be read; such a line
// refuses connections anyway.
func checkMieruPattern(string) error { return nil }

// ParseMieruConfig refuses mieru:// links: this build has no mieru.
func ParseMieruConfig(string) ([]Node, error) { return nil, errNoMieru("mieru link") }
