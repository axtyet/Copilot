[简体中文](https://github.com/soci-art/3uFPSync-iOS/releases/tag/v1.1.0-build3) | English

> [!WARNING]
> **This release is a fix for iOS 15/16. iOS 17 and later can ignore it.**
> Please report issues at: https://github.com/soci-art/3uFPSync-iOS/issues

# 3uFPSync-iOS v1.1.0 (build 3)

## Fixes

- Fixed the iOS 15/16 issue where the app still showed "Tunnel not connected" and install stage 0 reported "cannot connect to pairing port 10.7.0.1:62078" after LocalDevVPN was turned on

### Other
- Build number bumped to 3 (version stays 1.1.0)

## Compatibility

- Minimum OS: iOS 15.0
- iOS 15/16: classic loopback path (built-in loopback or LocalDevVPN; 10.7.0.1:62078 must be reachable)
- iOS 17/18/26/27: RSD / RemotePairing; VPN-free direct mode requires iOS 26.4+
- Wireless pairing: iOS 27

## Known limitations

- The built-in loopback requires a signature with the NetworkExtension entitlement (packet-tunnel-provider and allow-vpn); without it use LocalDevVPN or another external loopback
- IPAs encrypted by another account need the source FairPlay credentials
- The aid route has been removed
- iOS 15/16 classic first-time authorisation and TLS ATC are not yet verified on real devices

## Checksum

SHA-256 (`3uFPSync-iOS-1.1.0-build3-unsigned.ipa`, build 3):
`dfb0ac6ac1752df544b9e95bea100d634113d05e4c23e8c289aad5958c112cba`
