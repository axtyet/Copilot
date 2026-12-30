[简体中文](https://github.com/soci-art/3uFPSync-iOS/releases/tag/v1.1.0-build6) | English

> [!WARNING]
> **This release is a fix for iOS 15/16. iOS 17 and later can ignore it.**
> Please report issues at: https://github.com/soci-art/3uFPSync-iOS/issues

# 3uFPSync-iOS v1.1.0 (build 6)

## Fixes

- Fixed iOS 15/16 authorisation failing with "response packet truncated" when the authorisation service returns an empty response (issue #18)

## Compatibility

- Minimum OS: iOS 15.0
- iOS 15/16: classic loopback path (built-in loopback or LocalDevVPN; 10.7.0.1:62078 must be reachable)
- iOS 17/18/26/27: RSD / RemotePairing; VPN-free direct mode requires iOS 26.4+
- Wireless pairing: iOS 27

## Known limitations

- The built-in loopback requires a signature with the NetworkExtension entitlement (packet-tunnel-provider and allow-vpn); without it use LocalDevVPN or another external loopback
- IPAs encrypted by another account need the source FairPlay credentials
- The aid route has been removed
- iOS 15/16 classic first-time authorisation and TLS ATC are still under real-device verification

## Checksum

SHA-256 (`3uFPSync-iOS-1.1.0-build6-unsigned.ipa`, build 6):
`5322b618906df84488a5a054a22b6883225a1ef64935129fe74069cf4572f469`
