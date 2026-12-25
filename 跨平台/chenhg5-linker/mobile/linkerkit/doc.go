// Package linkerkit is the Go side of Linker for iOS and Android, bound
// with gomobile (iOS: Linkerkit.xcframework, make ios-framework; Android:
// an AAR) and used by both the app and its VPN. See docs/ios-plan.md
// ("Shared with Android" has the contract).
//
// In the app, NewManager runs the daemon (internal/daemon) in process and
// Manager.Call serves its HTTP API without a port; the native UI speaks
// the API documented in docs/api.md. The daemon's core is the VPN, driven
// over a unix socket in the shared directory with the same protocol the
// desktop uses for the Linker Helper (internal/core/remote). Host is what
// the app implements: start and stop the VPN, and say which network the
// phone is on.
//
// In the VPN (iOS Packet Tunnel, Android VpnService), StartTunnel runs
// only the core (sing-box) with a Platform the native side implements: it
// opens the tunnel interface, protects sockets (Android), reports the
// default network and names connection owners (Android). The VPN starts
// from the config the app last saved (ConfigFile), so it can start
// without the app.
//
// The bound API keeps to gomobile's types; structured values cross the
// boundary as JSON.
package linkerkit
