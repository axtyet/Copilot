# Build, sign, install, and run

> Reference device: `iPhone17,5` (iPhone 16e), iOS 27.0 RC `24A435`. Supported range:
> iOS **27.0 – 27.2.1** across the signed profile DB (41+ devices / 701+ builds). There are
> no machine/build string gates; the signed profile for the exact `hw.machine` +
> `kern.osversion` selects offsets, carrier fields, VA layout, slide pin/leak and ANE
> template data. Unknown builds fail closed.

## Requirements

* macOS with Xcode and the iOS SDK (the app targets arm64e; deployment target 16.0; links
  `IOKit`).
* A signing team and bundle identifier you can provision for on-device installs (substitute
  your own; do not rely on the upstream `DEVELOPMENT_TEAM` value in the Xcode project).
* Network access on first launch so the app can fetch and cache the signed profile from
  `https://lara-f2.pages.dev` (or pre-seed `Library/Caches/offsets_profiles/`).

## 1. Unsigned verification build (used for releases)

```bash
xcodebuild -project lara.xcodeproj -scheme lara -configuration Release -sdk iphoneos \
  -derivedDataPath /tmp/lara_dd build CODE_SIGNING_ALLOWED=NO
```

## 2. Package an IPA

```bash
rm -rf /tmp/lara_pkg && mkdir -p /tmp/lara_pkg/Payload
cp -R /tmp/lara_dd/Build/Products/Release-iphoneos/lara.app /tmp/lara_pkg/Payload/
(cd /tmp/lara_pkg && zip -qry /Users/pauyedin/Documents/DirtySlide/lara_port/lara/lara-f2.ipa Payload)
shasum -a 256 lara-f2.ipa > lara-f2.ipa.sha256
```

## 3. Verify the built bundle

```bash
APP=/tmp/lara_dd/Build/Products/Release-iphoneos/lara.app
plutil -p "$APP/Info.plist" | grep -E 'CFBundleShortVersionString|CFBundleVersion'  # 1.0.17 / 18
ls "$APP"/{en,zh-Hans,zh-Hant}.lproj/Localizable.strings
plutil -lint "$APP"/{en,zh-Hans,zh-Hant}.lproj/Localizable.strings
strings -a "$APP/lara" | grep -c 'Language Changed'    # 1
strings -a "$APP/lara" | grep -c 'PROFILE SELECTED'    # 1
```

Localization resources are UTF-8 `Localizable.strings` files compiled by Xcode to binary
plists in the app bundle. Verify no literal backslash-n issues by converting to JSON with
`plutil -convert json -o -` and checking values contain no `\\n` text.

## 4. Signed device build

```bash
xcodebuild -project lara.xcodeproj -scheme lara -configuration Release -sdk iphoneos \
  -derivedDataPath /tmp/lara_dd_signed -allowProvisioningUpdates build \
  DEVELOPMENT_TEAM=<YOUR_TEAM_ID> PRODUCT_BUNDLE_IDENTIFIER=<your.bundle.id> \
  CODE_SIGN_STYLE=Automatic
```

Install and launch:

```bash
UDID=<your-device-udid>
APP=/tmp/lara_dd_signed/Build/Products/Release-iphoneos/lara.app
BUNDLE=<your.bundle.id>

xcrun devicectl device install app --device "$UDID" "$APP"
xcrun devicectl device process launch --device "$UDID" "$BUNDLE"
```

## 5. CLI test modes (pass after `--`)

```bash
# Full data-only smoke: libkrw init + selftest, APFS chown/mode, VFS overwrite,
# root namecache listdir, decrypt self + synthetic Mach-O, SBX Option B escape,
# post-SBX kread/container write, OTA/ScreenTime roundtrip (needs readable plist).
xcrun devicectl device process launch --console --terminate-existing \
  --device "$UDID" -- "$BUNDLE" -primtest

# ANE model-count cap proof: 150 loads after raising D+0x7c
xcrun devicectl device process launch --console --terminate-existing \
  --device "$UDID" -- "$BUNDLE" -captest

# Remote signed profile fetch/verify/cache (Worker)
xcrun devicectl device process launch --console --terminate-existing \
  --device "$UDID" -- "$BUNDLE" -profilenet -profilenetonly

# Local profile signature/validation selftest
xcrun devicectl device process launch --console --terminate-existing \
  --device "$UDID" -- "$BUNDLE" -profiletest

# Lifecycle: background teardown + foreground reinit + RemoteCall
xcrun devicectl device process launch --console --terminate-existing \
  --device "$UDID" -- "$BUNDLE" -lifetest

# Double Initialize idempotence (exploit → vfs+sbx → fini → run → vfs+sbx)
xcrun devicectl device process launch --console --terminate-existing \
  --device "$UDID" -- "$BUNDLE" -doubleinit

# Sequential sysinit smoke (vfs_init then sbx_escape)
xcrun devicectl device process launch --console --terminate-existing \
  --device "$UDID" -- "$BUNDLE" -sysinit

# Read-only RC/offset probes
xcrun devicectl device process launch --console --terminate-existing \
  --device "$UDID" -- "$BUNDLE" -rcdump3
```

`-primtest` is the recommended data-only smoke. `-autorun` is the older aggressive path
(toggles real OTA/ScreenTime state and attempts RemoteCall); use it with care.
`-profiletest`, `-profilenet`, `-profilenetbad`, `-profilenetoffline`, `-profileclear` cover
the signed-profile pipeline.

## 6. What is in the built app

* `f2leak_tpl.hwx` (21-op read template, 294,912 B) and `leak23.hwx` (23-op write template,
  294,912 B) are copied into the app bundle and patched in memory per load using the signed
  profile `ane_template` and `ane_hwx_cpu_subtype`.
* `en.lproj`, `zh-Hans.lproj`, `zh-Hant.lproj` contain `Localizable.strings` (English,
  Simplified Chinese, Traditional Chinese; 735 entries each). English remains the default.
  Settings → Language can override the app language (stored in `AppleLanguages`; restart
  lara to apply; removing the override restores system default).
* No offsets profiles are bundled; the app fetches and caches signed profiles at runtime.
* `libxpf.dylib`, `libgrabkernel2.dylib` and `lara/lib/choma` sources are retained from
  upstream for provenance; the F2 path does not depend on them at runtime.
* The Xcode project is a synchronized root group: added `.m`/`.h`/`.swift`/`.lproj` files in
  `lara/` are picked up without `project.pbxproj` edits.

## 7. Device safety checklist

1. Record the panic baseline before each session:
   ```bash
   xcrun devicectl device info files --device "$UDID" \
     --domain-type systemCrashLogs | grep -c 'panic-'
   ```
2. Run one device agent / one app instance at a time.
3. Start with a lightweight launch; then `-primtest` when you want the SBX/VFS/OTA smoke.
4. If `krw_init` fails with `-7`, wait ~30 s and relaunch; if it still fails, reboot. The
   ANE state can stay dirty after a cancelled or failed run.
5. Reboot between full sweeps if you are exercising many model loads; the epoch cap is
   app-side and persists across app restarts.
6. Any new panic: capture the `.ips`, note the boot slide and `aned` pid, and stop.
7. OTA/ScreenTime plist edits require a reboot to take effect. Run the SBX escape first so
   the `"/"` read-write extension is active, and verify the plist read/write roundtrip.

## 8. Known build/runtime notes

* `ipabuild.sh` and `scripts/build_ipa.sh` are upstream scripts; the `xcodebuild` command
  above is what release builds use (unsigned Release IPA; re-sign for device installs).
* Upstream's `DEVELOPMENT_TEAM` value in the Xcode project is not usable for your device;
  pass `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_IDENTIFIER` on the command line.
* `*.ipa`, `*.ipa.zip`, `build/`, `__pycache__/` and `.DS_Store` are ignored by `.gitignore`
  and are not committed.
* Profiles are signed per machine/build; never reuse another build's profile.
