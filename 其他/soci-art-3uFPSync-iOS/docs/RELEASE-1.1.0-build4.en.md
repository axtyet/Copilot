[简体中文](https://github.com/soci-art/3uFPSync-iOS/releases/tag/v1.1.0-build4) | English

> [!WARNING]
> **This release is a fix for iOS 15/16. iOS 17 and later can ignore it.**
> Please report issues at: https://github.com/soci-art/3uFPSync-iOS/issues

# 3uFPSync-iOS v1.1.0 (build 4)

## Fixes

- Fixed the iOS 15/16 crash when tapping "device authorization / re-authorize" (issue #18)
- Fixed the iOS 15/16 crash at the end of the install flow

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

SHA-256 (`3uFPSync-iOS-1.1.0-build4-unsigned.ipa`, build 4):
`3e5d1d91fe4172f37a2d1b29e512149287b605e4c5c8f50785342f4dcd7131c5`
