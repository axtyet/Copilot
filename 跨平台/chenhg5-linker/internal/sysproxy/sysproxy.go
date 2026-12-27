// Package sysproxy points the operating system's HTTP/HTTPS/SOCKS proxy
// settings at Linker's local proxy and restores them.
package sysproxy

import (
	"errors"
	"net/netip"
	"strings"
)

// ErrUnsupported is returned on platforms without an implementation.
var ErrUnsupported = errors.New("system proxy is not supported on this platform")

// ErrAdminRequired is returned when macOS lets only an administrator
// change the network settings: the account is a standard one, or System
// Settings asks for an administrator to access system-wide settings.
var ErrAdminRequired = errors.New("macOS asks for an administrator")

// Bypass lists hosts that never go through the system proxy.
var Bypass = []string{"localhost", "127.0.0.1", "::1", "*.local", "10.*", "172.16.*", "192.168.*", "<local>"}

// windowsOverride is Bypass as Windows' ProxyOverride value: entries joined
// with ";", and IPv6 addresses in brackets. WinHTTP refuses a list with a
// bare "::1" (WinHttpOpen fails with ERROR_INVALID_PARAMETER), which
// stops Windows from fetching certificate revocation lists (#508);
// "[::1]" is accepted, and WinINet and browsers read it too.
func windowsOverride(bypass []string) string {
	out := make([]string, len(bypass))
	for i, b := range bypass {
		if a, err := netip.ParseAddr(b); err == nil && a.Is6() {
			b = "[" + b + "]"
		}
		out[i] = b
	}
	return strings.Join(out, ";")
}

// Status is the current OS proxy setting.
type Status struct {
	Enabled bool   `json:"enabled"`
	Server  string `json:"server,omitempty"` // host:port
	// Other: the proxy is on but points at another program, not at this
	// Linker. The daemon fills it in (it knows Linker's port).
	Other bool `json:"other,omitempty"`
	// Services lists the network services changed (macOS).
	Services []string `json:"services,omitempty"`
}

// Ours: the system proxy is on and points at this Linker. Switches and
// check marks show this, not Enabled: turning "off" another program's proxy
// would cut that program off.
func (s *Status) Ours() bool { return s != nil && s.Enabled && !s.Other }

// Enable sets the OS proxy to host:port for HTTP, HTTPS and SOCKS.
func Enable(host string, port int) error { return enable(host, port) }

// Disable turns the OS proxy off.
func Disable() error { return disable() }

// DisableAt turns off only the proxy settings that point at one of servers
// (host:port), and leaves any other proxy as it is (macOS, for the Linker
// Helper).
func DisableAt(servers ...string) error { return disableAt(servers...) }

// Get reads the OS proxy setting.
func Get() (Status, error) { return get() }
