# Release and versioning policy

This is how Linker is versioned and released. Every release follows it. Change the policy here first, in a reviewed pull request, before a release does something different.

All version numbers follow [Semantic Versioning 2.0.0](https://semver.org/spec/v2.0.0.html): `MAJOR.MINOR.PATCH`, with an optional pre-release suffix (`-beta.N`, `-rc.N`).

## Version lines

Linker has three version lines. Each has its own tag prefix and its own numbers.

| Line | What it covers | Tag | Version comes from | GitHub release |
| --- | --- | --- | --- | --- |
| **Linker** | Desktop apps (macOS, Windows, Linux), the `linker` CLI and daemon, OpenWrt packages, Linux server archives | `vX.Y.Z` | The `version` input of the release workflow | Yes, marked **latest** |
| **Android** | The Android app (APKs) | `android-vX.Y.Z` | The tag (from the first independent release) | Yes, **never** marked latest |
| **iPhone** | The iOS app (TestFlight, App Store) | `ios-vX.Y.Z+BUILD` | `MARKETING_VERSION` in `ios/project.yml`, plus the build number | No |

The **shared Go core** (`internal/...`, `mobile/linkerkit`) is one codebase used by all three. It has no tag of its own. Its version is the nearest `v` tag, as `git describe --match 'v[0-9]*'` gives it (for example `v0.9.2-14-gabc1234`). The core inside a phone build reports that version.

### Linker

- Tags are `vMAJOR.MINOR.PATCH`, always on a commit of `main`.
- A release is made by running the release workflow by hand with `version` set to the tag. The run creates the tag on the commit it ran from. Pushing a `v*` tag also starts the workflow; prefer the manual run.
- The workflow stamps the version into every package: the Go binaries (`internal/version.Version`), the Mac `Info.plist`, the Windows file resources, the `.deb`, `.rpm`, AppImage and OpenWrt packages.
- Local and development builds take their version from `git describe --match 'v[0-9]*' --tags --always --dirty`. The updater treats such a build (`v0.9.2-3-gabc`) as newer than `v0.9.2`, and a build with no version as a development build that is never offered an update.
- The GitHub release is marked **latest**. The desktop updater, the README download link and its badge all read `releases/latest`.

### Android

- **v0.7.30 was the last Linker release that ships APKs.** From then on Android has its own line, starting at **1.0.0** (`android-v1.0.0`).
- `versionName` is the tag without `android-v`.
- `versionCode = MAJOR * 1000000 + MINOR * 1000 + PATCH`. MINOR and PATCH stay below 1000. `scripts/android-release.sh info` works it out. It is the formula the joint releases used, so v0.7.30 has 7030 and `android-v1.0.0` ships 1000000: the code keeps increasing, and Android accepts the new line as an update.
- A pre-release has the same `versionCode` as its final release (the suffix is dropped). Android installs an equal `versionCode` over the old one, so testers can move to the final release.
- Android GitHub releases are **never** marked latest: desktop updaters read `releases/latest`.
- The desktop updater only accepts `vX.Y.Z` tags. The Android app's update check reads only `android-v` releases and never `releases/latest`.
- The signing key and `applicationId` (`dev.linker.android`) never change ([android-plan.md §6](android-plan.md#6-code-layout-build-and-release)).

### iPhone

- `CFBundleShortVersionString` is `MARKETING_VERSION` in `ios/project.yml`. **Keep it the same across TestFlight uploads.** Apple runs Beta App Review again, which can take days, on the first build of every new version for external testers; further builds of the same version reach testers within minutes. So fixes and features during the beta ship as new builds of the current version (0.2.0 today).
- Raise `MARKETING_VERSION` only when the owner decides to: for an App Store submission, or for a beta that should read as a new version and is worth the wait. Follow SemVer as above when you do.
- `CFBundleVersion` (the build number) must be strictly higher for every upload, and is what tells builds of one version apart. `ios/scripts/testflight.sh` sets it to the UTC time (`YYYYMMDDHHMM`) unless `BUILD` is given. Do not override it with a lower number.
- Tag the uploaded commit `ios-vX.Y.Z+BUILD`, for example `ios-v0.2.0+202612280510` (SemVer build metadata). `ios-v0.2.0` alone was the first 0.2.0 build. There is no GitHub release for iOS.
- The iPhone app does not check GitHub for updates. TestFlight and the App Store tell users.

### Both phone apps

- Each shows its own version and the version of the Linker core it contains, in Settings > About.
- Each phone release names its core version in its release notes.

## What MAJOR, MINOR and PATCH mean

While Linker is 0.x:

- **PATCH** (`0.9.1` → `0.9.2`): bug fixes, security fixes, translations, docs, and dependency updates that do not change behaviour. **Never** a new feature, a new setting or a behaviour change.
- **MINOR** (`0.9.2` → `0.10.0`): new features, new settings, behaviour changes. While 0.x, also breaking changes. A breaking change must have a **Breaking changes** note in the CHANGELOG with migration steps.
- **MAJOR**: not used while 0.x.

From 1.0.0 on, a breaking change requires a MAJOR release. MINOR adds features compatibly. PATCH stays fixes only.

The phone lines follow the same rules from their first version. Android starts at 1.0.0, so a breaking change in the Android app needs a MAJOR from the start.

## Public contracts: what counts as breaking

A change is breaking when it breaks one of these contracts for an existing user, script or older component.

| Contract | Rule |
| --- | --- |
| **Profile file** (`profile.yaml`, [profile.md](profile.md)) | Older profiles keep loading, and are migrated automatically when needed. Keys a version does not know are kept when it saves, at every level ([A profile from a newer Linker](profile.md#a-profile-from-a-newer-linker)). Removing a key or changing its meaning is breaking. |
| **HTTP API** `/v1` and its JSON ([api.md](api.md)) | Additive only: new endpoints, new optional fields, new reason codes. Clients ignore what they do not know. Removing or renaming a field, changing its type or meaning, or making an optional input required is breaking and needs deprecation first. Every answer carries `Linker-Version`, which the CLI uses to warn when it is older than the daemon. |
| **CLI** | Commands, flags, exit codes and the JSON output (`linker schema` lists them) keep working. New commands, flags and fields may be added. |
| **Helper protocol** (macOS and Linux) | A newer app must work with an older Helper. See below. |
| **Import, export and backup formats** ([backups.md](backups.md)) | A newer Linker restores every backup and export an older one wrote. A change older versions cannot read bumps the envelope `version` and is called out in the CHANGELOG. |
| **Minimum OS versions** | Dropping a supported OS version is breaking. Today: macOS 12, Windows 10 with WebView2, Ubuntu 24.04 / Debian 13 / Fedora 39, OpenWrt 24.10 (ipk) and 25.12 (apk), Android 8.0 (`minSdk 26`), iOS 17. |

### The Helper protocol

The Linker Helper runs the core in enhanced mode, as root. App updates do not replace it, so a newer app often talks to an older Helper.

- The Helper reports a **revision** (`internal/helperrev`): a fingerprint of the code that runs in it, sing-box and the Go release included. It is not the Linker version. `make helper-revision` regenerates it, and a test fails when it is stale.
- When the Helper's revision differs from the app's, the app reports the Helper as `outdated` and `helper_stale` in `GET /v1/status`, shows a banner, and offers the update (`POST /v1/helper/install`, `linker helper update`). See [When the Helper needs an update](enhanced-mode.md#when-the-helper-needs-an-update).
- The Helper also reports its **features** (`core.HelperFeatures`, such as `limits` or `device_mac`). The app gates a Helper-side capability on that feature name, not on the revision, so an unrelated Helper change does not switch a feature off. Without the feature, the app falls back or hides the option.
- While the Helper is outdated, the app keeps working with it in a reduced form: Linker's own group types compile to url-test until the Helper is updated.
- Rules: every new Helper capability gets a feature name. A feature name never changes meaning. The app never refuses to start the core because the Helper is older. A release that changes Helper code says "This version updates the Linker Helper." in its CHANGELOG section.

## Deprecation

1. Announce it in the CHANGELOG and in the docs for the contract, with what to use instead.
2. Keep it working, with a warning (on stderr, in the API response, or in the app), for at least **two MINOR releases**.
3. Then remove it: while 0.x in a MINOR release, from 1.0 on only in a MAJOR release. The removal is listed under **Breaking changes**.

## Pre-releases

- Tags: `vX.Y.Z-beta.N` and `vX.Y.Z-rc.N` (and `android-vX.Y.Z-beta.N`, `android-vX.Y.Z-rc.N`).
- Published as GitHub pre-releases, never marked latest, never offered by any update check.
- Used when a MINOR is large or risky and testers should try it first. A PATCH does not need one.
- A pre-release counts as older than its final release, so testers are offered the final release when it ships.

**Status today.** The desktop updater already ignores pre-releases (it reads `releases/latest` and refuses a release marked prerelease) and counts `v0.9.0-beta.1` as older than `v0.9.0`. The Linker release workflow does **not** support pre-releases yet (the Android one does): its first check rejects any version with a suffix, and it publishes without `--prerelease` or `--latest=false`. Until it does, no beta or rc is published.

The [Mac prerelease workflow](../.github/workflows/prerelease-mac.yml) is separate: it makes a signed test build of the Mac app for one person, from any branch, with a suffix such as `-tailnet.1`. It is a test build, not a release, and this policy does not cover it.

## Cadence: what goes where

- **Serious bugs** ship in a PATCH as soon as the fix is verified: a crash, data loss, a security issue, cannot connect, a broken update.
- **Other fixes** are batched into the next PATCH, within days.
- **Features** wait for the next MINOR. A MINOR ships when its features are reviewed and CI is green on `main`.
- No feature goes into a PATCH, however small.
- The phone apps release on their own schedule: when they have changes visible on the phone, or core fixes that matter on phones.

## Support

- Only the latest Linker release and the latest phone builds are supported.
- While 0.x there are no backports to older lines: fixes go forward into the next release.
- From 1.0 on, the latest MINOR gets PATCH releases.

## Who releases, and from where

- The maintainers, and the lead agent acting for them.
- Releases are made only from `main`. A fix for a release lands on `main` first, then ships in the next release.

## Release checklist

### Linker (`vX.Y.Z`)

1. **CI is green on `main` for the exact commit** being released (every job of the CI workflow, not only the release workflow's own `make vet` and `make test`).
2. **Pick the number** by the rules above: any feature or behaviour change means MINOR.
3. **CHANGELOG.md** has a section for the version, newest first, in this format (the release workflow publishes this section as the release notes and fails without it):
   - `## vX.Y.Z`
   - `**Downloads.**`, then bullets for Windows (the `.exe` link), Mac (the `.dmg` link) and **All files** (what each file is, and `SHA256SUMS`). Copy the block from the previous release and change the version. Up to v0.7.30 it also had an Android bullet and a sentence on the APKs; from v0.8.0 on both go.
   - One sentence on what the release is about.
   - English bullets on user-facing changes, each starting with a bold topic (`- **Topic:** ...`). Breaking changes come first, under **Breaking changes**, with migration steps. A release that changes Helper code says "This version updates the Linker Helper."
   - A line `**中文**`, then the same in Chinese: the downloads block (headed `**下载。**`), the sentence and the bullets.
   - Security fixes are described neutrally: what was affected and that it is fixed, with "(security fix)" after the topic. No exploit details, no proof of concept.
4. **Run the release workflow** (Actions → Release → Run workflow) on `main` with:
   - `version`: `vX.Y.Z`;
   - `mac_runner`: `github` (Apple silicon), `github-intel` when those are short, or `self-hosted` (the maintainer's Mac, label `linker-release`).
   The workflow builds every package, signs and notarises the Mac app when the secrets are set, attests every file, publishes only files that match the attested checksums, then downloads the packages on Linux, Windows and macOS and checks them (`scripts/verify-release.sh`). Its summary lists how long each job waited and ran.
5. **If a Mac job never got a runner**, rerun the failed jobs later (`gh run rerun <id> --failed`). To check a published release again, run the workflow with `verify_only` (and `signed`, `attested` as they apply).
6. **After publishing:** open the release and check the assets and `SHA256SUMS`; check that it is marked latest; install the update from the previous version on at least one desktop.
7. **Announce** in the Telegram group and the usual promotion channels, in English and Chinese.

### Android (`android-vX.Y.Z`)

1. CI green on `main` for the exact commit, as above.
2. Pick the number by the rules above.
3. CHANGELOG.md section `## android-vX.Y.Z`, same format, naming the core version it contains ("Linker core v0.9.2").
4. **Run the Android release workflow** (Actions → Release Android → Run workflow) on `main` with `version`: `X.Y.Z`. Pushing the tag starts it too; prefer the manual run. It refuses a commit that is not on `main` and a version lower than one released before. It runs the tests, builds the signed APKs (per ABI and universal), checks their version, code, signature and signing certificate, attests them, publishes them as a GitHub release with `--latest=false`, checks that `releases/latest` is still a `v` release, then downloads the files and checks them again. It publishes `-beta.N` and `-rc.N` as pre-releases.
5. Install over the previous version on a phone.
6. Announce, as above.

### iPhone (`ios-vX.Y.Z+BUILD`)

1. CI green on `main` for the exact commit, as above (the `ios` job builds the app).
2. Leave `MARKETING_VERSION` as it is, unless the owner decided on a new version (see above).
3. CHANGELOG.md section `## ios-vX.Y.Z (build BUILD)`, same format, naming the core version and only what changed since the last build. Use it for TestFlight's "What to Test".
4. `TEAM=<team id> ios/scripts/testflight.sh` on a Mac (`make ios-archive TEAM=...` first, as a check). Leave `BUILD` at its default.
5. Answer export compliance for the build in App Store Connect ([ios/README.md](../ios/README.md#releasing-to-testflight)), then release it to testers.
6. Tag the uploaded commit `ios-vX.Y.Z+BUILD` and push the tag.
7. Announce, as above.

## Where versions are set

| What | File / variable | How |
| --- | --- | --- |
| Linker release version | `release.yml` input `version` → `VERSION` | Set when running the workflow |
| Local and dev builds | `Makefile`: `VERSION ?= $(shell git describe ...)` | Automatic |
| Version in Go binaries | `internal/version.Version`, set by `-ldflags` in `Makefile` | From `VERSION` |
| Mac bundle version | `Makefile`: `APP_VERSION` → `cmd/linker-app/build/Info.plist` (`@VERSION@`) | From `VERSION` (`v1.2.3` → `1.2.3`) |
| Windows file and product version | `Makefile` windows targets (`--file-version`, `--product-version`) | From `VERSION` |
| Linux and OpenWrt packages | `scripts/linux-package.sh`, `scripts/openwrt-package.sh` | From `VERSION` |
| Android `versionName`, `versionCode` | `android/app/build.gradle.kts`: Gradle properties `linkerVersion`, `linkerVersionCode` | Passed by `release-android.yml` from the tag; dev default `0.0.0-dev` / `1` |
| iOS version | `ios/project.yml`: `MARKETING_VERSION` | By hand, only when the owner decides on a new version |
| iOS build number | `ios/scripts/testflight.sh`: `BUILD` → `CURRENT_PROJECT_VERSION` | Default UTC `YYYYMMDDHHMM` |
| Core version in phone apps | `Makefile` `LDFLAGS` in `ios-framework` and `android-aar` | From `VERSION` |
| Helper revision | `internal/helperrev/revision.txt` | `make helper-revision`; a test fails when stale |

## Not done yet

The policy above is ahead of the repository in these places. Each needs a change before the release that depends on it.

- **Pre-releases** in `release.yml`: accept `-beta.N` and `-rc.N`, and publish them with `--prerelease --latest=false`.
- **`main` only.** `release.yml` does not check that it runs on `main` (`release-android.yml` does), and CI green on `main` is checked by hand for both.

## Linker 1.0.0

The owner decides when Linker becomes 1.0.0, once all of these hold:

- The profile format, the HTTP API and the CLI are stable and documented as contracts.
- The deprecation rule has been honoured for at least two MINOR releases.
- There are no known data-loss bugs.
- Builds are signed (and notarised on macOS) on every desktop platform.
