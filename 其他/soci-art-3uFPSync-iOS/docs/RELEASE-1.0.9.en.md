[简体中文](https://github.com/soci-art/3uFPSync-iOS/releases/tag/v1.0.9) | English

> [!WARNING]
> **The iOS 15/16 classic first-time authorisation, TLS ATC and install cancel/progress paths have not been verified on real devices yet.**
> Please report issues at: https://github.com/soci-art/3uFPSync-iOS/issues

# 3uFPSync-iOS v1.0.9

## Fixes

- Fixed the upload stalling mid-way (most often around 80% progress)
- Fixed the cancel message showing "write failed"; it now reports "Canceled"
- Fixed the staging cleanup wrongly reporting that the file was removed by the system after the connection is gone

## Compatibility

- Minimum OS: iOS 15.0
- iOS 15/16: classic loopback path
- iOS 17/18/26/27: RSD/RemotePairing
- Wireless pairing: iOS 27

## Known limitations

- The built-in loopback requires a signature with the NetworkExtension entitlement; without it use LocalDevVPN or an external loopback
- IPAs encrypted by another account need the source FairPlay credentials
- The aid route has been removed
- If an upload still stalls and 3 resumes fail, the install reports an error; retry
