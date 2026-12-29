# System & Camera preference tweaks

This fork adds preference-backed tweak screens on top of the existing data-only
VFS/SBX surfaces. They do not use RemoteCall or kernel writes; they edit the
same preference plists SpringBoard and the Camera app read.

## What was added

### System Tweaks (`Tweaks → System → System Tweaks`)

A searchable, collapsible list of SpringBoard and system preference switches,
grouped into Home Screen, Lock Screen, Power, Status Bar, Notifications,
Display, Safari, Clipboard, Accessibility, Gestures, AirDrop, Writing
Direction, Date & Time, Spotlight, Developer, Feature Flags, and Experimental.

Highlights:

- SpringBoard motion and layout: stop Quick Action title truncation and allow
  limited window resizing on all apps on iOS 26+ (the animation-specific
  switches live in Animation Tweaks below).
- Lock Screen and power: hide the back-to-app breadcrumb, hide Lock Screen
  notifications, keep the screen awake while charging, disable auto-dim, hide
  the charging banner and low-power alerts.
- Status bar and notifications: numeric RSSI, single-tap Control Center,
  build number in the status bar, suppress the No SIM alert, allow
  notifications while screen sharing.
- System behaviour: Unlimited Safari tabs, Safari automatic dark mode, disable
  Universal Clipboard, announce/sound pastes, hide the Back Tap confirmation
  banner, enhanced Music Haptics, Raise to Wake haptic, AirDrop Everyone mode,
  forced RTL/LTR writing direction, seconds in system time.
- Feature Flags: `CornerPocket` overrides SpringBoard's boot-cached feature
  flag plist (requires the new Spotlight UI and a reboot).
- Experimental bundle: hidden Dynamic Island keys, hidden internal apps,
  hardware button droplets, and `SBForceButterfly`.

### Animation Tweaks (`Tweaks → User Interface → Animation Tweaks`)

- **UI animation speed** slider: writes `UIAnimationDragCoefficient` to
  `com.apple.UIKit.plist` (lower is faster; 1.00 is stock; 0.58/0.68 are good
  fast values) and enables the `UIPreferences` flag in
  `/private/var/preferences/FeatureFlags/Domain/UIKit.plist`. UIKit and
  feature flags are cached at boot, so the UI marks this as reboot-required.
- **Reduce Motion** (`ReduceMotionEnabled` in `com.apple.Accessibility`) for a
  system-wide motion reduction.
- **System Animations**: the animation-related SpringBoard toggles (skip
  unlock icon fly-in, disable App Switcher snapshots, disable parallax,
  disable page-dot parallax, freeze the Clock icon second hand).

### Flag Flipper (`Tweaks → System → Flag Flipper`)

A generic editor for `/private/var/preferences/FeatureFlags/Domain/*.plist`:
lists every discovered domain file and its flags, toggles each override as
`{ Enabled = true/false }`, and accepts a custom domain + flag name for flags
that are not present yet. Each changed flag is backed up before writing;
`Restore Changed Flags` restores and removes the snapshot. Feature flags are
cached at boot, so every write reports a reboot requirement.

### Solarium Safe Disable (`Tweaks → SpringBoard → Liquid Glass`)

A softer iOS 27 disabler that avoids the aggressive
`com.apple.SwiftUI.DisableSolarium` key (which is known to break Control Center
and other surfaces). It enables `UISolariumForceFallback` and
`SolariumForceFallback`, removes specular highlights, outer refraction, clear
glass shadows, the search shadow, glass buttons and Lock Screen glass, and
clears `DisableSolarium` so the UI stays usable. `Undo Safe Mode Keys` removes
the safe-mode keys, and `Reset Tweaks` restores the saved original
GlobalPreferences plist. Respring after applying.

### Feature Flags (`Tweaks → System → System Tweaks → Feature Flags`)

- **CornerPocket**: writes
  `CornerPocket = { Enabled = true }` to
  `/private/var/preferences/FeatureFlags/Domain/SpringBoard.plist`, matching
  the override path shared by @itspdfu for iOS 27. The flag also requires the
  new Spotlight UI and is cached at boot, so a reboot is required.
- **UIKit/UIPreferences**: enabled automatically with the animation-speed
  override (writes `UIPreferences = { Enabled = true }` to
  `/private/var/preferences/FeatureFlags/Domain/UIKit.plist`).

### Camera Tweaks (`Tweaks → Apps → Camera Tweaks`)

Hidden Camera preferences grouped into Viewfinder, Capture, Video, and
Advanced: live histogram, telephoto zoom PIP, viewfinder pro indicators,
always-visible shutter/white-balance/aperture/focus readouts, orientation
guide, single-shot self-timer, preserve-all-settings, night starburst
mitigation, C2PA provenance, dual front/rear video, mute video audio,
alternate Camera layout, and Personal Photographer (iOS 27, device-gated).

### Liquid Glass additions (`Tweaks → SpringBoard → Liquid Glass`)

Added the missing iOS 26/27 glass switches (clear-glass drop shadows, search
field shadow, glass buttons, Lock Screen glass, frosted gray UIKit fallback,
developer opt-out override, hardware check, and all-specular highlights).
The restore action now actually writes the saved GlobalPreferences plist back
to disk; before it only replaced the in-memory dictionary.

## Storage and safety model

`PreferenceStore` in `lara/views/tweaks/systemtweaks/PreferenceStore.swift`:

1. Resolves the live preferences file under
   `/private/var/mobile/Library/Preferences/` and falls back to the older
   `/var/Managed Preferences/mobile/` path when present.
2. Captures the original value (including "absent") for every key it changes
   into `Documents/LaraPreferenceBackups/<domain>.plist`, before the first
   write. Restore writes those originals back and removes the snapshot.
3. Flushes `cfprefsd` with `_CFPreferencesFlushCachesForIdentifier` (looked up
   with `dlsym`, so it degrades to a no-op if unavailable) before reading and
   after writing, so cached preferences do not clobber direct disk edits.
4. Writes through `laramgr.lara_overwritefile`, preferring SBX and using VFS
   only as a safe fallback. For VFS-only writes the binary plist is padded to
   the exact original file size with a reserved `laraPrefsPadding` string; the
   VFS writer zeroes trailing bytes, which would otherwise corrupt a binary
   plist trailer. If the new plist cannot fit, the write fails with a message
   asking for Sandbox escape rather than truncating the file.
5. Reads the plist back and verifies each changed/removed key before reporting
   success, then posts the domain's Darwin reload notifications (Accessibility
   and Sharing) and suggests a respring for SpringBoard-facing domains.

SpringBoard keys are written to both `.GlobalPreferences` and
`com.apple.springboard` (mirror) because bound SpringBoard defaults can read
from either domain depending on the iOS build. A failed springboard mirror is
reported as a warning, not a failure, as long as the primary domain write
succeeded.

Feature-flag overrides use their own paths under
`/private/var/preferences/FeatureFlags/Domain/` (`SpringBoard.plist` and
`UIKit.plist`), bypass cfprefsd, and set the UI into a reboot-required result
instead of offering a respring. The Flag Flipper keeps its own per-key backups
under `Documents/LaraPreferenceBackups/FeatureFlags/` and verifies every flip
by reading the file back. The `UIAnimationDragCoefficient` override also
writes to the existing `com.apple.UIKit.plist` path (Managed Preferences when
present, otherwise Library/Preferences), which is where TrollStore UI-speed
tools have historically stored it.

### Known limits

- Keys are private preferences. They can be ignored by a given iOS build or
  device, and some are gated to internal builds (marked in the UI).
- VFS-only writes cannot grow a preference plist; run Sandbox escape first.
- Some changes need a respring, a force-quit of the target app (Camera/Safari),
  or a full reboot to become authoritative.
- Camera features are device-gated: the switch requests the feature; the Camera
  app decides whether the hardware supports it.

## Existing tweak fixes made alongside this work

- `SpringboardColorManager.revertFiles` no longer throws after the first
  successful file, and `applyColor` now applies every file in a multi-file
  type instead of stopping after the first.
- `SpringBoardView` now actually hides and restores the Home Bar via
  `MaterialKit.framework/Assets.car` and the bundled `HomeBarAssets.car`.
- `OTAView` text now describes the VFS writer instead of the removed
  launchd RemoteCall path.

## Credits for preference keys

Key names and domains are drawn from [leminlimez/Nugget](https://github.com/leminlimez/Nugget)
and the GPL-3.0 [Facet](https://github.com/huami1314/Facet) /
[Samae](https://github.com/Mikasa-san/Samae) catalogs. The `CornerPocket`
FeatureFlags/Domain path and plist shape come from @itspdfu's iOS 27 note
(reposted on X); the `UIAnimationDragCoefficient` / `UIKit/UIPreferences`
mechanism is from the TrollStore/Tapsmith and SBTweaker notes. The SwiftUI
screens, storage layer, padding/verification logic, and lara integration were
written for this project.
