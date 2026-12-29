[简体中文](https://github.com/soci-art/3uFPSync-iOS/releases/tag/v1.0.8) | English

> [!WARNING]
> **The iOS 15/16 classic first-time authorisation, TLS ATC and install cancel/progress paths have not been verified on real devices yet.**
> Please report issues at: https://github.com/soci-art/3uFPSync-iOS/issues

# 3uFPSync-iOS v1.0.8

## What's new

- Supports both **3uTools (c1f2) and i4 (a775)** authorisation routes
- The built-in LocalDevVPN ships in both c1f2 and a775 variants
- Manually imported IPAs are handled according to the current authorisation service; c1f2/a775 can be converted between each other
- New: iOS 15/16 support:
  - Connect to `10.7.0.1:62078` through any loopback (built-in loopback, LocalDevVPN, or another reflection solution)
  - First-time authorisation with a classic pairing file
  - classic ATC supports both plaintext and TLS
  - classic AFC upload + installation_proxy install
  - Install progress, cancel and failure classification
- iOS 17/18/26/27 keep the existing RSD/RemotePairing path; the classic branch does not affect them
- Authorisation records are stored separately for 3u/i4 in the Keychain and survive reinstall / pairing-file replacement
- Displays the first-authorisation time for 3uTools and i4 separately
- Logs and progress:
  - dynamic 3u/i4 logs
  - 6 language translations
  - old staging cleaned before upload
  - 128 KB upload chunks, 60 s timeout, immediate disconnect on cancel
- Rejects IPAs with mixed c1f2/a775 selectors
- Source credentials are kept only in the local Keychain; UDIDs are masked in logs

## Compatibility

- Minimum OS: iOS 15.0
- iOS 15/16: classic loopback path
- iOS 17/18/26/27: RSD/RemotePairing
- Wireless pairing: iOS 27

## Known limitations

- The built-in loopback requires a signature with the NetworkExtension entitlement; without it use LocalDevVPN or an external loopback
- IPAs encrypted by another account need the source FairPlay credentials
- The aid route has been removed
