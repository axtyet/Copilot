//go:build !windows

package tunmark

// Hold: only Windows marks enhanced mode for the whole computer; elsewhere
// the Helper serves one account and the adapter's name says the rest.
func Hold() (release func(), err error) { return func() {}, nil }

// InUse: see Hold.
func InUse() bool { return false }
