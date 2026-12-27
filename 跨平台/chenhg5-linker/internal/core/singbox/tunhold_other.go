//go:build !windows

package singbox

// tunHold: only Windows marks enhanced mode for the whole computer. Tests
// replace it.
var tunHold = func() (func(), error) { return func() {}, nil }
