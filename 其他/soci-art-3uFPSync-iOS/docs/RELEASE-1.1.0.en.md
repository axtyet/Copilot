[简体中文](https://github.com/soci-art/3uFPSync-iOS/releases/tag/v1.1.0) | English

> [!WARNING]
> **The iOS 15/16 classic first-time authorisation and TLS ATC paths are still not verified on real devices (this fix is based on the issue #16 log and a code-path review).**
> If you run into problems on iOS 15/16, please update to the [pre-release](https://github.com/soci-art/3uFPSync-iOS/releases/tag/v1.1.0-build10).
> Please report issues at: https://github.com/soci-art/3uFPSync-iOS/issues

# 3uFPSync-iOS v1.1.0

## Fixes

### iOS 15/16 authorization and install
- Fixed "device authorization / re-authorize" failing with `code=15 InvalidService` on iOS 15/16 (issue #16): device authorization now uses the classic loopback path (it was excluded before and fell into the iOS 17+ CoreDeviceProxy / RSD route); missing classic pairing or an unreachable 10.7.0.1:62078 now reports a clear message
- Classic `com.apple.atc` no longer sends an RSDCheckin (that message belongs only to the iOS 17+ `.shim.remote` service); fixes the ATC frame desync
- Re-authorization now stops right after the authorization rewrite (no IPA stages)
- Classic install retries once after a keybag-class failure (`e8008018` / `ApplicationVerificationFailed` / code signature / keybag …) by running the authorization sync first
- Offline install after authorization: skips online authorization and shows the "use saved device authorization" stage / skip log, same as the RSD path
- Classic ATC TLS read/write waits raised to 25 s / 15 s (was 8 s) so timeouts are reported by the 30 s watchdog; plain ATC recv timeout 3 s → 10 s
- Fixed classic ATC connections and AFC sockets not being closed
- Cancelling an install now reports "Canceled" instead of the raw socket / AFC error

### VPN-free direct mode
- VPN-free direct mode (ldprobe + CoreDeviceProxy) is now limited to iOS 26.4+; on iOS 17–26.3 composite pairing files go straight to remote pairing + loopback, and a classic-only file reports the "remote pairing required" message
- Home screen: iOS 17–26.3 shows "VPN-free · Requires iOS 26.4+"; iOS 15/16 shows "iOS 15/16 · Loopback required"

### Other
- Authorization state (first authorization time) stays in the Keychain per provider (3u / i4); uninstall, reinstall, or changing/clearing the pairing file does not clear it

## Compatibility

- Minimum OS: iOS 15.0
- iOS 15/16: classic loopback path (enable the built-in loopback or LocalDevVPN; 10.7.0.1:62078 must be reachable)
- iOS 17/18/26/27: RSD / RemotePairing; VPN-free direct mode requires iOS 26.4+
- Wireless pairing: iOS 27

## Known limitations

- The built-in loopback requires a signature with the NetworkExtension entitlement; without it use LocalDevVPN or an external loopback
- IPAs encrypted by another account need the source FairPlay credentials
- The aid route has been removed
- iOS 15/16 classic first-time authorisation and TLS ATC are not yet verified on real devices

## Checksum

SHA-256 (`3uFPSync-iOS-1.1.0-unsigned.ipa`):
`541a2833b5d21d0a7b580ccad0c23120d9a5375408a71b494e44949125f3e721`
