<div align="center">

<img src="assets/hero.svg" alt="SwiftFlClash: FlClash on iPhone" width="100%">

<h3>The FlClash you know, now on iOS</h3>

The interface and core come from [FlClash](https://github.com/concord-net/FlClash); the VPN and tab bar are native to iOS.<br>
Maintained by one person, and kept up to date with upstream.

[![TestFlight](https://img.shields.io/badge/TestFlight-Join%20the%20beta-0D96F6?style=for-the-badge&logo=apple&logoColor=white)](https://testflight.apple.com/join/4yP8Jyw5)
[![Telegram](https://img.shields.io/badge/Telegram-Group-26A5E4?style=for-the-badge&logo=telegram&logoColor=white)](https://t.me/SwiftFlClashCommunity)

[简体中文](README.md) · **English**

[Install](#install) · [Features](#features) · [Limits](#current-limits) · [Feedback](#feedback) · [Development](#development)

</div>

## Install

You need iOS 16 or later.

1. Get [TestFlight](https://apps.apple.com/app/testflight/id899247664) from the App Store.
2. Open the **[invitation link](https://testflight.apple.com/join/4yP8Jyw5)** on your iPhone, then tap Accept and Install.

A beta build lasts 90 days; update before it expires.

<details>
<summary><b>Sign it yourself instead</b></summary>

<br>

This takes a **paid Apple developer account**. Apple does not grant a free Apple ID the Network Extension capability
the VPN needs, so the proxy cannot work without one.

1. Sign in to GitHub, open the [latest successful build](https://github.com/Arispex/FlClash/actions/workflows/ios.yaml?query=branch%3Aios+is%3Asuccess), and download the unsigned IPA from Artifacts at the foot of the page.
2. Unzip it, then sign and install it as the [requirements](ios_signing.md) say.

</details>

> [!NOTE]
> SwiftFlClash is unofficial, maintained by one person, and not affiliated with the FlClash team.
> For Android and desktop, use the [upstream releases](https://github.com/concord-net/FlClash/releases/latest).

## Features

| | |
| --- | --- |
| **System VPN** | The Concord core runs in an iOS Packet Tunnel extension, so the proxy keeps working after you quit the app. |
| **Native tab bar** | It is the system's own, placed by iOS, and at home on iPhone Duo too. |
| **MITM and scripts** | HTTPS decryption, rewrites, capture and scripts, with modules from Surge, Loon, Quantumult X and Stash. |
| **The FlClash you know** | Profiles, proxy groups, rules, connections and logs are upstream's, and follow its updates. |
| **Open source, no ads** | Released under GPL-3.0, like upstream. |

### Ready for iPhone Duo

Closed or open, upright or on its side, the tab bar moves to where the system wants it. Left to right: closed upright,
closed on its side, open on its side, open upright.

<p align="center">
  <img src="assets/duo-tab-bar.svg" alt="On iPhone Duo the tab bar is at the side when closed or open on its side, and at the foot when open upright" width="92%">
</p>

## Current limits

- iPad has not been tested.
- Links such as `clash://` do not import a profile yet; add it inside the app.
- On-demand connection is not supported yet.
- iOS gives a VPN extension 50 MB of memory, so a very large rule set, or large responses with MITM on, may drop the connection.

## Feedback

| What | Where |
| --- | --- |
| A problem only on iOS, or an idea specific to iOS | [Open an issue](https://github.com/Arispex/FlClash/issues/new/choose) |
| Questions about usage, subscriptions and nodes | [Telegram group](https://t.me/SwiftFlClashCommunity) |
| A problem the official Android or desktop app has too | [Upstream issues](https://github.com/concord-net/FlClash/issues) |

Hide subscription links and node details before you post a screenshot or a log.

## Development

This repository maintains iOS only and syncs the rest. `main` mirrors upstream untouched; the iOS work lives on `ios`.

Building takes a Mac with Xcode 27, plus Flutter, Go and Rust in the versions
[upstream names](../README.md#build-from-source):

```bash
git clone --recursive https://github.com/Arispex/FlClash.git
cd FlClash
flutter pub get
make package-ios METHOD=unsigned
```

The IPA lands in `dist/`. To help maintain the app, start with the [maintenance guide](../.agents/ios-fork.md).

## Thanks

Most of SwiftFlClash is the work of the authors of [FlClash](https://github.com/concord-net/FlClash) and
[Concord](https://github.com/concord-net/concord). If you like it, star upstream first.

Released under the [GPL-3.0 license](../LICENSE).
