[简体中文](https://github.com/soci-art/3uFPSync-iOS/releases/tag/v1.1.0-build10) | English

> [!WARNING]
> **This release is a fix for iOS 15/16. iOS 17 and later can ignore it.**
> Please report issues at: https://github.com/soci-art/3uFPSync-iOS/issues

## Fixes

- Fixed iOS 15/16 still showing "tunnel not connected" after enabling LocalDevVPN, and stage 0 reporting that the pairing port 10.7.0.1:62078 could not be reached
- Fixed the iOS 15/16 crash when tapping "device authorization / re-authorize" (issue #18)
- Fixed the iOS 15/16 crash at the end of the install flow
- Fixed iOS 15/16 authorisation failing with "response packet truncated" (issue #18)
- Fixed iOS 15/16 authorisation failing at the classic ATC stage because the TLS client identity could not be created (issue #18)
- Fixed iOS 15/16 classic ATC being closed by the device right after the TLS handshake, which made sending RequestingSync time out (issue #18)
- Fixed the crash during iOS 15/16 first-time authorisation (issue #18)
- Fixed iOS 15/16 classic services being closed by the device right after the TLS handshake because the network lockdown heartbeat session was missing (issue #18)
- Added a timeout to the iOS 15/16 install stage so it no longer waits forever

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

SHA-256 (`3uFPSync-iOS-1.1.0-build10-unsigned.ipa`, build 10):
`50bb4fce137471c0b192ff34e5fa050c7002415108b3fb269ff4be96695f37e6`
