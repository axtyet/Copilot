//go:build !darwin

package helper

// Resolvers differ between platforms; only macOS service DNS is managed here.
func flushDNS()                         {}
func pointDNSAt(dir, addr string) error { return nil }
func restoreDNS(dir string) error       { return nil }

func prepareDNSAt(dir, addr string) error { return nil }
