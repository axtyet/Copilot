# lara-f2 port notes — Cyanide / Fluidity integration (v1.0.28)

All four port branches were merged into `main` (on top of v1.0.27 `390f738`):
`port/home` (`83a1676`), `port/status` (`3d9e778`), `port/tools` (`e4afda3`),
`port/fluid` (`6730982`). Shared integration edits:

- `TweaksView.swift`: added `Cyanide Ports` hub links (Home/SpringBoard/Lock Screen,
  Status/Theming/System, Tools & JS Tweaks) and `Fluidity` in SpringBoard.
- `lara-Bridging-Header.h`: imports `classes/cyanide_home/CHome.h` (home C helpers).
- `Info.plist`: `cyanide`/`lara` URL schemes for CarPlay shortcut; `lara.swift`
  forwards `.onOpenURL` to `CyanideHomeURLHandler`.
- Localization: added top-level Cyanide/Fluidity navigation keys to en/zh-Hans/zh-Hant;
  all other new port strings fall back to their English key via `L()`/`NSLocalizedString`.
- Dedupe: kept ONE implementation per overlapping feature. Home/SpringBoard/Lock Screen
  features are kept in `cyanide_home` (Home Layout Extras, SBCustomizer Extras,
  SpringBoard Tools, Axon Lite, App Switcher Grid, iPad Dock, Switcher Auto-Close,
  Gravity Lite, Drag Coefficient, CarPlay without Siri, Disable App Library, Icon Fly-In,
  New App Dots, Wake/Backlight animations, Double-Tap to Lock, Lock Screen Duration).
  Status keeps its unique features (StatBar, NSBar, NiceBar Lite, SnowBoard Lite, LiveWP,
  Passcode Style, Powercuff, Location Simulator/Services, Watch Pairing Override,
  Call Recording Sound, OTA Extras, Supervision, MobileGestalt Extras, Dynamic Stage Lite,
  FastLockX Lite, Stage Strip, Font Patcher, Tendies, Locked App Previews, Silent
  Automations, Kill All Apps) plus Locked Previews (needed by Silent Automations).
  Duplicate status backends/views for the overlapping features were removed.
- Symbol collision fix: `CHRemote.h` namespaces the home remote helper API to `ch_r_*`
  / `ch_remote_*` so the status `CYRemoteCompat` layer keeps its own `r_*` symbols.
- Credits/licenses: Cyanide AGPL-3.0 (kolbicz/Cyanide) with copies in
  `classes/cyanide_status/LICENSE_Cyanide_AGPL-3.0.txt`,
  `classes/cyanide_home/LICENSE_Cyanide_Home_AGPL-3.0.txt`,
  `classes/cyanide_tools/LICENSE_Cyanide_Tools_AGPL-3.0.txt`; Cyanide upstream credits
  include opa334, wh1te4ever, rooootdev, kolbicz, d1y, hxhlb, tomt000, rpetrich,
  Julio Verne, leminlimez and the Cyanide README list. Fluidity GPL-3.0
  (RomashkaTea/Fluidity) with `classes/fluidity/LICENSE_Fluidity_GPL-3.0.txt` and
  `NOTICE_Fluidity.txt`; Fluidity/Terminus lineage credits: 0xjohnny, ecc521,
  forcequit, htrowii, weezerOSINT, Zword, Alfie CG, opa334, wh1te4ever, Siguza.
  Built-in Settings → Credits lists these credits and license notices; top-level
  license files are also bundled in the app.
  No Cyanide/Fluidity exploit, kernel R/W, offsets, or compatibility gates were ported;
  everything uses lara's existing primitives.


---

# Home / SpringBoard / Lock Screen (port/home)

# Cyanide Home / SpringBoard / Lock Screen port — integration notes

Ported from **Cyanide** by kolbicz (AGPL-3.0, https://github.com/kolbicz/Cyanide),
plus the layout/drag-coefficient tweak logic that Cyanide credits to kolbicz's
upstream tweaks. Only feature/tweak logic and UI were ported. **No Cyanide
exploit, kernel read/write, offsets, RemoteCall implementation, or sandbox
code is included.** Everything runs on lara's existing primitives
(`laramgr.sbProc` / `RemoteCall`, `mgr.vfs*` / `sbx`, `mgr.dsready` / `rcready`
/ `vfsready` / `sbxready` state).

All new files live under two directories and are auto-included by the Xcode
synchronized root group:

- `lara/classes/cyanide_home/` — ObjC/C helpers + one `.m` per tweak/feature
  (`CHRemote`, `CHViewWalk`, `CHJournal`, `CHLayoutExtras`, `CHSBCustomizer`,
  `CHAxonLite`, `CHAppSwitcherGrid`, `CHFloatingDock`, `CHLockedPreviews`,
  `CHCarPlaySiri`, `CHSBMaterials`, `CHSwitcherAutoClose`, `CHGravityLite`,
  `CHDragCoefficient`, `CHDisableAppLibrary`, `CHIconFlyIn`, `CHNewAppDots`,
  `CHWakeAnimation`, `CHBacklightFade`, `CHDoubleTapLock`, `CHLockScreenDuration`).
- `lara/views/tweaks/cyanide/home/` — one Swift view per tweak/feature plus
  `CyanideHomeRuntime.swift` (log callback/session helper) and
  `CyanideHomeTweaksView.swift` (hub with per-view readiness guards).

## Features ported

- **Home Screen**: Home Layout Extras (extra home/dock padding + per-icon
  scaling, iOS 26 transform path + restore); Hide Home Bar (zeroes
  MaterialKit `Assets.car` via lara VFS, with local backup + restore);
  SBCustomizer deltas (page arrangement / first & other page icon capacities,
  auto-move app to Dock, durable Hide Home Labels, Dock labels; grid/dock
  controls are not duplicated, base values are configurable).
- **SpringBoard**: Axon Lite (notification grouping live loop); App Switcher
  Grid; iPad Dock / floating Dock with App Library; SpringBoard Tools
  (CoreMaterial in-memory recipe override: Visible / Color / Disabled);
  Switcher Auto-Close (bundle ID list); Gravity Lite (physics + explosion);
  Drag Coefficient (SpringBoard animation speed); CarPlay without Siri
  (per-connection lift, auto-apply toggle while lara is open, `cyanide://carplay`
  + `lara://carplay` URL handler, Shortcuts AppIntent).
- **Lock Screen**: Locked App Previews; Lock Screen Duration
  (`SBMinimumLockscreenIdleTime`, remote + plist fallback, read/apply/remove);
  Double-Tap to Lock.
- **SpringBoard memory patches** (all journaled with per-tweak undo): Disable
  App Library, Disable Icon Fly-In, Hide New App Dots, Zero Wake Animation,
  Zero Backlight Fade, Double-Tap to Lock, Drag Coefficient.
- **Already in lara, not duplicated**: RemoteCall Customizer (status bar,
  hide labels, home grid, dock columns, floating dock, grid switcher, debug
  overlay, HUD, upside-down), SpringBoard Customizer material files, Liquid
  Glass, dirtyZero, Passcode Theme, Show Hidden Icons, and Cyanide's
  `lara_tools` re-export of lara tools.

## Required integration snippets

### 1. Bridging header — `lara/lara-Bridging-Header.h`

Add after `#import "screentime.h"`:

```objc
#import "classes/cyanide_home/CHome.h"
```

(This exposes the C helpers/types in `CHome.h` to the new Swift views. It was
applied temporarily for the local Release build check and reverted in the
committed tree as requested.)

### 2. Tweaks list — `lara/views/tweaks/TweaksView.swift`

Add a section (or put the link in the existing SpringBoard section). The hub
gates each child view by readiness:

```swift
Section(header: HeaderLabel(text: "Cyanide Home", icon: "house.fill")) {
    NavigationLink("Cyanide Home Tweaks", destination: CyanideHomeTweaksView(mgr: mgr))
        .disabled(!mgr.dsready)
}
```

Per-view guards inside `CyanideHomeTweaksView`:

- SpringBoard RemoteCall views: `.disabled(!mgr.rcready)`
- Hide Home Bar: `.disabled(!mgr.vfsready && !mgr.sbxready)` (apply needs `vfsready`)
- Lock Screen Duration: `.disabled(!mgr.rcready && !mgr.vfsready && !mgr.sbxready)`
- CarPlay without Siri: `.disabled(!mgr.dsready)`

### 3. URL scheme for `cyanide://carplay` / `lara://carplay`

`lara/Info.plist` — add URL types (merge with any existing URL scheme entries):

```xml
<key>CFBundleURLTypes</key>
<array>
    <dict>
        <key>CFBundleURLName</key>
        <string>com.roooot.lara.actions</string>
        <key>CFBundleURLSchemes</key>
        <array>
            <string>cyanide</string>
            <string>lara</string>
        </array>
    </dict>
</array>
```

`lara/lara.swift` — forward incoming URLs (for example on the `TabView` or
root view inside `WindowGroup`):

```swift
.onOpenURL { url in
    _ = CyanideHomeURLHandler.handle(url)
}
```

`CyanideHomeURLHandler.handle` accepts `cyanide://carplay` and
`lara://carplay`. Shortcuts AppIntent `CarPlayWithoutSiriIntent` and
`CyanideHomeShortcuts` are auto-discovered from the new Swift file; they
require lara to have live kernel access already (run the exploit once first)
and will not cold-start the exploit.

### 4. Localization keys

The new views use `L()` / `LF()` / `HeaderLabel` / `Alertinator` and standard
SwiftUI `Text`/`NavigationLink` literals. Add the keys below to
`lara/en.lproj/Localizable.strings` (English key = key) and translate for
`zh-Hans.lproj` / `zh-Hant.lproj`. Keys extracted from the added Swift files:

```text
"Add at least one bundle ID." = "Add at least one bundle ID.";
"App Library disabled for this SpringBoard session." = "App Library disabled for this SpringBoard session.";
"Applied. Respring to refresh the Home Screen." = "Applied. Respring to refresh the Home Screen.";
"Apply Auto-Close List" = "Apply Auto-Close List";
"Apply Drag Coefficient" = "Apply Drag Coefficient";
"Apply Duration" = "Apply Duration";
"Apply Layout Extras" = "Apply Layout Extras";
"Apply SBCustomizer Extras" = "Apply SBCustomizer Extras";
"Apply SpringBoard Tools" = "Apply SpringBoard Tools";
"Apply failed or could not verify the coefficient. Check the log." = "Apply failed or could not verify the coefficient. Check the log.";
"Apply failed or was partial. Check the log." = "Apply failed or was partial. Check the log.";
"Applying SBCustomizer extras…" = "Applying SBCustomizer extras…";
"Applying SpringBoard Tools…" = "Applying SpringBoard Tools…";
"Applying drag coefficient…" = "Applying drag coefficient…";
"Applying gravity…" = "Applying gravity…";
"Applying layout…" = "Applying layout…";
"Assets.car restored. Respring to reload the stock home bar." = "Assets.car restored. Respring to reload the stock home bar.";
"Assets.car zeroed. Respring to see the hidden home bar." = "Assets.car zeroed. Respring to see the hidden home bar.";
"Auto-close observers installed." = "Auto-close observers installed.";
"Backing up and zeroing MaterialKit Assets.car…" = "Backing up and zeroing MaterialKit Assets.car…";
"Backlight fade zeroed." = "Backlight fade zeroed.";
"Backup" = "Backup";
"Blur:" = "Blur:";
"CarPlay Process" = "CarPlay Process";
"CarPlay didn't change. Check the log." = "CarPlay didn't change. Check the log.";
"CarPlay isn't connected right now. Apply again while the car shows \\"CarPlay Not Available\\"." = "CarPlay isn't connected right now. Apply again while the car shows \\"CarPlay Not Available\\".";
"CarPlay without Siri" = "CarPlay without Siri";
"CarPlay works without Siri until the car disconnects." = "CarPlay works without Siri until the car disconnects.";
"Clean Up (Restore Stock Dock)" = "Clean Up (Restore Stock Dock)";
"Cleanup was partial; respring restores the stock Dock." = "Cleanup was partial; respring restores the stock Dock.";
"Color" = "Color";
"Could not apply Locked App Previews. Check the log." = "Could not apply Locked App Previews. Check the log.";
"Could not enable the iPad Dock. Check the log." = "Could not enable the iPad Dock. Check the log.";
"Could not install observers. Check the log." = "Could not install observers. Check the log.";
"Could not read the preference." = "Could not read the preference.";
"Creating the iPad Dock…" = "Creating the iPad Dock…";
"Current floor: %lld seconds." = "Current floor: %lld seconds.";
"Current value" = "Current value";
"Disable App Library" = "Disable App Library";
"Disable App Library failed. Check the log." = "Disable App Library failed. Check the log.";
"Disable Icon Fly-In" = "Disable Icon Fly-In";
"Disable Icon Fly-In failed. Check the log." = "Disable Icon Fly-In failed. Check the log.";
"Disabled" = "Disabled";
"Disabling App Library…" = "Disabling App Library…";
"Disabling icon fly-in…" = "Disabling icon fly-in…";
"Dock State" = "Dock State";
"Dock relaid out." = "Dock relaid out.";
"Done." = "Done.";
"Double-Tap to Lock failed. Check the log." = "Double-Tap to Lock failed. Check the log.";
"Double-tap to lock enabled." = "Double-tap to lock enabled.";
"Drag Coefficient" = "Drag Coefficient";
"Drag coefficient applied for this session." = "Drag coefficient applied for this session.";
"Enable Double-Tap to Lock" = "Enable Double-Tap to Lock";
"Enable Grid App Switcher" = "Enable Grid App Switcher";
"Enable iPad Dock" = "Enable iPad Dock";
"Enter a duration of at least 1 second, or use Remove." = "Enter a duration of at least 1 second, or use Remove.";
"Explosion" = "Explosion";
"Failed to write the preference. Check the log." = "Failed to write the preference. Check the log.";
"Failed to zero MaterialKit Assets.car. Check the log." = "Failed to zero MaterialKit Assets.car. Check the log.";
"Failed. Check the log." = "Failed. Check the log.";
"Gravity applied. Tap Explosion or Stop." = "Gravity applied. Tap Explosion or Stop.";
"Gravity could not be applied. Check the log." = "Gravity could not be applied. Check the log.";
"Gravity stopped; icon positions restored." = "Gravity stopped; icon positions restored.";
"Hide Home Bar" = "Hide Home Bar";
"Hide New App Dots" = "Hide New App Dots";
"Hide New App Dots failed or was partial. Check the log." = "Hide New App Dots failed or was partial. Check the log.";
"Hiding new app dots…" = "Hiding new app dots…";
"Home screen label hook restored." = "Home screen label hook restored.";
"Icon fly-in disabled for this session." = "Icon fly-in disabled for this session.";
"Initialize RemoteCall on SpringBoard first (Applying tab)." = "Initialize RemoteCall on SpringBoard first (Applying tab).";
"Installing double-tap recognizers…" = "Installing double-tap recognizers…";
"Kernel access is not ready. Open lara, run the exploit once, then try again." = "Kernel access is not ready. Open lara, run the exploit once, then try again.";
"Kernel access is not ready. Run the exploit first." = "Kernel access is not ready. Run the exploit first.";
"Layout applied. On iOS 26+ the transform may reset after rotation or a page swipe." = "Layout applied. On iOS 26+ the transform may reset after rotation or a page swipe.";
"Layout apply failed. Check the log." = "Layout apply failed. Check the log.";
"Lift CarPlay Lock-out" = "Lift CarPlay Lock-out";
"Lifting the CarPlay Siri lock-out…" = "Lifting the CarPlay Siri lock-out…";
"Locked app previews hidden again." = "Locked app previews hidden again.";
"Locked app previews restored." = "Locked app previews restored.";
"Locking app previews again…" = "Locking app previews again…";
"New app dots hidden for this session." = "New app dots hidden for this session.";
"No backup found." = "No backup found.";
"No dock icon views were changed." = "No dock icon views were changed.";
"No hook to restore in this SpringBoard session." = "No hook to restore in this SpringBoard session.";
"Operation failed or is unavailable on this SpringBoard build." = "Operation failed or is unavailable on this SpringBoard build.";
"Preference written. Respring to apply." = "Preference written. Respring to apply.";
"Read Current Value" = "Read Current Value";
"Registering exit observers…" = "Registering exit observers…";
"Relaying out iPad Dock…" = "Relaying out iPad Dock…";
"Relayout Dock" = "Relayout Dock";
"Relayout did not complete." = "Relayout did not complete.";
"RemoteCall Not Ready" = "RemoteCall Not Ready";
"Remove (Restore Stock)" = "Remove (Restore Stock)";
"Removing observers…" = "Removing observers…";
"Reset All to Visible" = "Reset All to Visible";
"Reset Selection to All" = "Reset Selection to All";
"Reset failed." = "Reset failed.";
"Reset to Visible. Tap Apply to restore Apple's recipes." = "Reset to Visible. Tap Apply to restore Apple's recipes.";
"Restore Assets.car" = "Restore Assets.car";
"Restore Home Labels" = "Restore Home Labels";
"Restore Stock (1.00)" = "Restore Stock (1.00)";
"Restore Stock Layout" = "Restore Stock Layout";
"Restore Stock Switcher" = "Restore Stock Switcher";
"Restore failed. Check the log." = "Restore failed. Check the log.";
"Restoring MaterialKit Assets.car from backup…" = "Restoring MaterialKit Assets.car from backup…";
"Restoring locked app previews…" = "Restoring locked app previews…";
"Restoring stock layout…" = "Restoring stock layout…";
"Restoring the stock Dock…" = "Restoring the stock Dock…";
"Running (tick %d), waiting for Notification Center." = "Running (tick %d), waiting for Notification Center.";
"Running (tick %d)." = "Running (tick %d).";
"Running. Keep lara in the foreground." = "Running. Keep lara in the foreground.";
"Selection reset to All." = "Selection reset to All.";
"Shortcuts action: \\"CarPlay without Siri\\" (requires lara already running with kernel access)." = "Shortcuts action: \\"CarPlay without Siri\\" (requires lara already running with kernel access).";
"Show Locked App Previews" = "Show Locked App Previews";
"SpringBoard Tools applied. Respring to restore Apple's recipes." = "SpringBoard Tools applied. Respring to restore Apple's recipes.";
"Stock" = "Stock";
"Stock (no floor set)." = "Stock (no floor set).";
"Stock Dock restored." = "Stock Dock restored.";
"Stock layout restored." = "Stock layout restored.";
"Stop (Keep Cards)" = "Stop (Keep Cards)";
"Stop (Lock Previews Again)" = "Stop (Lock Previews Again)";
"Stop did not complete." = "Stop did not complete.";
"Stop did not complete. Respring to restore the default." = "Stop did not complete. Respring to restore the default.";
"Stop failed." = "Stop failed.";
"Stopped." = "Stopped.";
"Stopping gravity…" = "Stopping gravity…";
"Stopping…" = "Stopping…";
"Switcher cards are kept again." = "Switcher cards are kept again.";
"This iOS version has no CarPlay Siri check. Nothing changed." = "This iOS version has no CarPlay Siri check. Nothing changed.";
"URL: cyanide://carplay or lara://carplay" = "URL: cyanide://carplay or lara://carplay";
"Undo" = "Undo";
"Undo (Remove Recognizers)" = "Undo (Remove Recognizers)";
"Undo (Restore App Library)" = "Undo (Restore App Library)";
"Undo Journaled Change" = "Undo Journaled Change";
"Undo completed." = "Undo completed.";
"Undo completed. Respring if the App Library page is still hidden." = "Undo completed. Respring if the App Library page is still hidden.";
"Undoing Disable App Library…" = "Undoing Disable App Library…";
"Updated %d dock icon label(s)." = "Updated %d dock icon label(s).";
"VFS is not ready." = "VFS is not ready.";
"VFS must be initialized (vfsready) to zero the file page." = "VFS must be initialized (vfsready) to zero the file page.";
"Visible" = "Visible";
"Wake animation zeroed." = "Wake animation zeroed.";
"Zero Backlight Fade" = "Zero Backlight Fade";
"Zero Backlight Fade failed. Check the log." = "Zero Backlight Fade failed. Check the log.";
"Zero Wake Animation" = "Zero Wake Animation";
"Zero Wake Animation failed. Check the log." = "Zero Wake Animation failed. Check the log.";
"Zeroing backlight fade…" = "Zeroing backlight fade…";
"Zeroing wake animation…" = "Zeroing wake animation…";
"iPad Dock enabled for this session." = "iPad Dock enabled for this session.";
```

Section titles / navigation titles / footer descriptions in the new views are
plain SwiftUI string literals and are localized through the normal
`Localizable.strings` lookup; add them to the same catalogs if translated.

### 5. Credits

- **Cyanide** by kolbicz — https://github.com/kolbicz/Cyanide — AGPL-3.0.
  Ported tweaks/UI: Axon Lite, SBCustomizer, Layout Extras, Drag Coefficient,
  App Switcher Grid, iPad Dock, Locked App Previews, CarPlay without Siri,
  SpringBoard Tools, Lock Screen Duration, Switcher Auto-Close, Gravity Lite,
  Disable App Library / Icon Fly-In / New App Dots / Wake Animation /
  Backlight Fade / Double-Tap to Lock, Hide Home Bar, shared remote-ObjC helper
  layer and view-walk helper.
- Upstream layout spacing/scaling and drag-coefficient tweak logic credited by
  Cyanide to kolbicz's upstream tweaks (used with attribution per upstream).
- lara's existing primitives/UI conventions (ruter / lara team).

## Behavior / safety notes

- All SpringBoard memory patches use lara's `mgr.sbProc` RemoteCall and the
  journal in `CHJournal.m` (UserDefaults key `LaraCHUndo`). Apply/Undo is per
  SpringBoard process/boot; a respring clears all patches.
- Live-loop views (Axon Lite, Gravity Lite) need lara in the foreground
  because lara's lifecycle teardown destroys the SpringBoard RemoteCall when
  the app leaves the foreground. Stop/onDisappear attempts cleanup first.
- Hide Home Bar backs up `MaterialKit.framework/Assets.car` to
  `Documents/CH_MaterialKit_Assets.car.backup` before zeroing and can restore
  from that backup.
- CarPlay without Siri attaches to the running `CarPlay` process with a fresh
  lara `RemoteCall` for the current connection only; Siri itself stays off.
  Auto-apply is opt-in and only runs while lara is open and kernel access is
  ready.
- SpringBoard Tools stores its config in `UserDefaults` under
  `CYSpringBoardToolsConfig` (same key as Cyanide) and applies in SpringBoard
  memory until respring.

## Build check

Verified in the isolated worktree on branch `port/home` with:

```bash
xcodebuild -project lara.xcodeproj -scheme lara -configuration Release \
  -sdk iphoneos -derivedDataPath <temp>/ch_home_dd build CODE_SIGNING_ALLOWED=NO
```

Result: `** BUILD SUCCEEDED **` with the temporary bridging-header import
above (reverted before commit so shared files stay untouched). No added file
contains the forbidden upstream project token.


---

# Status / Theming / System / Experimental (port/status)

# PORT_NOTES — Cyanide Status / Theming / System / Experimental → lara

Ported into branch `port/status` (worktree `lara_port_status`, based on lara main v1.0.27).
No device access was used. All privileged logic uses lara's existing primitives:
`laramgr` state (`dsready`, `vfsready`, `sbxready`, `rcready`), `RemoteCall`
(`mgr.sbProc`, `laramgr.rcdestroy/rcinit`, `RemoteCall(process:useMigFilterBypass:)`),
`vfs_*` / `sbx_*` / `mgr.lara_overwritefile` / `mgr.vfsread`, and lara's APFS helpers.
No Cyanide exploit, kernel read/write, RemoteCall replacement, offset tables, or
method code was copied. No hardcoded offsets, no SPTM/AMFI logic, no compatibility
gates. Shared files were not edited.

## Attribution / Credits (AGPL-3.0)

Ported feature/tweak logic and UI adaptations are from **Cyanide** by kolbicz
(https://github.com/kolbicz/Cyanide, GNU AGPL-3.0). A copy of the license is in
`lara/classes/cyanide_status/LICENSE_Cyanide_AGPL-3.0.txt`. Upstream identifiers
that carried a project-specific codename were neutralized to `cy_*` / `CY*` in the
ported files; the banned substring is absent from all added files, comments and
strings.

Additional upstream credits carried over from the ported tweaks:
- cyanide-ios by d1y (StatBar/NSBar/NiceBar Lite/SnowBoard Lite/LiveWP adaptations)
- rpetrich (Powercuff)
- hxhlb/cyanide by Banana (iPad/Floating Dock)
- leminlimez (Nugget) and rooootdev (mond) for the .tendies format/install approach
- rooootdev/lara (MobileGestalt editor, Passcode origins, Font Overwrite/patcher concept)
- seo (RemoteCall) and the lara RemoteCall bridge
- Julio Verne (Gravity)
- huamidev (GestaltX; Green Tea restriction flag idea)
- kolbicz (CoreLocation simulation prototype) and ezzuldinSt (LSpoof references)
- All lara contributors and the existing lara PasscodeView/FontPicker/OTAView/GestaltView work.

## Integration snippets (shared files deliberately NOT edited)

Add a hub link to `lara/views/tweaks/TweaksView.swift`:

```swift
Section(header: HeaderLabel(text: "Cyanide Status", icon: "ant.fill")) {
    NavigationLink("Status / Theming / System / Experimental",
                   destination: CyanideStatusHubView(mgr: mgr))
        .disabled(!mgr.dsready)
}
```

Or add granular links (disabled conditions match each feature's readiness):

```swift
// Status Bar
NavigationLink("StatBar", destination: StatBarView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("NSBar", destination: NSBarView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("NiceBar Lite", destination: NiceBarLiteView(mgr: mgr)).disabled(!mgr.rcready)

// Theming
NavigationLink("SnowBoard Lite", destination: SnowBoardLiteView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("LiveWP", destination: LiveWPView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("Passcode Style (Extras)", destination: PasscodeStyleView(mgr: mgr)).disabled(!mgr.sbxready)

// System
NavigationLink("Powercuff", destination: PowercuffView(mgr: mgr)).disabled(!mgr.dsready)
NavigationLink("Location Simulator", destination: LocationSimulatorView(mgr: mgr)).disabled(!mgr.dsready)
NavigationLink("Location Services", destination: LocationServicesView(mgr: mgr)).disabled(!mgr.dsready)
NavigationLink("Watch Pairing Override", destination: WatchPairingOverrideView(mgr: mgr)).disabled(!mgr.sbxready)
NavigationLink("Call Recording Sound", destination: CallRecordingSoundView(mgr: mgr)).disabled(!mgr.sbxready)
NavigationLink("OTA Updates (Extras)", destination: OTAExtrasView(mgr: mgr)).disabled(!mgr.sbxready && !mgr.vfsready)
NavigationLink("Supervision", destination: SupervisionView(mgr: mgr)).disabled(!mgr.sbxready)
NavigationLink("MobileGestalt Extras", destination: MobileGestaltExtrasView(mgr: mgr)).disabled(!mgr.sbxready)

// Experimental / Beta
NavigationLink("Dynamic Stage Lite", destination: DynamicStageLiteView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("FastLockX Lite", destination: FastLockXLiteView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("Stage Strip", destination: StageStripView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("Font Patcher", destination: FontPatcherView(mgr: mgr)).disabled(!mgr.sbxready && !mgr.vfsready)
NavigationLink("Tendies Wallpapers", destination: TendiesView(mgr: mgr)).disabled(!mgr.sbxready)

// SpringBoard Extras
NavigationLink("Floating Dock", destination: FloatingDockView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("App Switcher Grid", destination: AppSwitcherGridView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("Locked App Previews", destination: LockedPreviewsView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("Silent Automations", destination: SilentAutomationsView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("Auto-Close Switcher", destination: SwitcherAutoCloseView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("CarPlay without Siri", destination: CarPlaySiriView(mgr: mgr)).disabled(!mgr.dsready)
NavigationLink("Gravity Lite", destination: GravityLiteView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("Axon Lite", destination: AxonLiteView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("Kill All Apps", destination: KillAllAppsView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("SpringBoard Materials", destination: SpringBoardMaterialsView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("SpringBoard Customizer", destination: SpringBoardCustomizerView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("SpringBoard Tweaks", destination: SpringBoardTweaksView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("Layout Extras", destination: LayoutExtrasView(mgr: mgr)).disabled(!mgr.rcready)
NavigationLink("Animation Speed", destination: DragCoefficientView(mgr: mgr)).disabled(!mgr.rcready)
```

### Bridging imports

**None required.** `lara-Bridging-Header.h` was not edited. The ported Objective-C/C
files live under `lara/classes/cyanide_status/` and are compiled automatically by
the project's `PBXFileSystemSynchronizedRootGroup`. Swift views call C-ABI wrappers
in `CYStatusAPI.m` / `CYRemoteCompat.m` through `@_silgen_name` declarations in
`lara/views/tweaks/cyanide/status/CyanideStatusSupport.swift`. Existing bridged lara
functions (`ota_set_disabled`, `findcachedataoff`, `mgr.lara_overwritefile`, etc.)
are used directly.

Resources `Themes-iOS6.plist`, `StartDisclosureWithTone.m4a` and
`StopDisclosure.caf` were copied into `lara/classes/cyanide_status/` and are present
in the built `.app` bundle (verified after build).

### Localization keys

English fallback works without adding keys. To localize, add these keys to
`lara/en.lproj/Localizable.strings` (and zh-Hans/zh-Hant as desired):

```text
%@ failed. Check the log.
%@ failed: %@
%@ saved.
%@ succeeded.
%@: %d item(s).
%d digits
%d of %d update daemons blocked.
%lld s
Action failed. Check the log.
Actions
Activate Supervision
Adapting font…
Adapts a normal font to the system font's weight axes (and each Lock Screen clock face for the collection) before overwriting. The original is backed up in Documents/Fonts/Originals. Respring to apply.
All privileged actions use lara's existing RemoteCall, VFS and SBX primitives. Ported from Cyanide (AGPL-3.0); see PORT_NOTES.md for attribution and integration notes.
Allows Rotation
Already supervised by another organization; left unchanged.
Already supervised by lara.
Also target strict hosts
Altitude (m)
Angular Resistance
Animation Drag Coefficient
Applied %d file(s), failed %d.
Applied thermal level: %@.
Applied.
Applied. Reboot to see changes.
Applied. Respring if a surface did not refresh.
Applied. Respring if layout did not update.
Applied. Undo or respring to revert.
Applied: %@
Apply
Apply / Start Overlay
Apply Auto-Close List
Apply Axon Lite
Apply Coefficient
Apply Customizer
Apply failed or partially applied. Check the log.
Apply failed. Check the log.
Apply iPad Dock
Apply Layout Extras
Apply Lock Screen Duration
Apply MobileGestalt Extras
Apply Pairing Override
Apply Passcode Style
Apply Powercuff Level
Apply SpringBoard Tools
Apply SpringBoard Tweaks
Apply Theme in SpringBoard
Apply Wallpaper
Apply while the car is connected. Attaches to the CarPlay process and makes its Siri monitor answer YES for this connection.
Applying theme…
Applying…
Apps
Arrange Pages
Attaching to CarPlay…
Attaching to thermalmonitord…
Attempt Unlock
Attempt Unlock Now
Authorized (shown)
Auto-add App to Dock
Backed up files
Backs up the stock sounds in Documents/CallRecordingSoundBackups before replacing them. Respring or restart call services for the change to take effect.
Backups discarded. A future Apply will treat the current art as the original.
Battery
Battery Temp
Below 1.0 speeds up SpringBoard animations; above 1.0 slows them down.
Block on Flashlight
Block on Low Power Mode
Block on Music
Blur
Bottom Center
Bottom Left
Bottom Right
Bounce
Bundle IDs separated by spaces or commas
Cache
CarPlay isn't connected.
CarPlay process
CarPlay works without Siri until the car disconnects.
Celsius
Center
Check Connection
Clear All Keys
Clear failed.
Clear Override
Cleared %d override key(s).
Cleared selected digits.
Clearing override…
Close All Running Apps
Closed %d app(s).
Closing apps…
Coefficient
Color
Compatibility index missing or unreadable.
Content
Coordinates
Copies descriptor folders into PosterBoard's extension store with fresh wallpaper ids and restarts PosterBoard. At most 10 wallpapers per install.
Could not load MobileGestalt cache.
Could not read CloudConfigurationDetails.plist.
Could not read disabled.plist.
Could not read patched font.
Could not read the plist.
Could not serialize the property list.
CPU Usage
Current
Current floor
Current IP
Current Keypad
Custom Text
Date
Date / Time
Deactivate Supervision
Delete
Denied (hidden)
Diagnostic Logging
Disable Always-On Retry
Disable App Library
Disable Icon Fly-In
Disable OTA Updates
Disable Wallpaper Parallax
Disabled
Disabling OTA updates…
Discard Original Backups
Disclosure sounds
Display
Dock & Grid
Dock app bundle ID
Dock Extra Left
Dock Extra Right
Dock Icon Scale %
Dock icons: %d
Dock Spacing
Done.
Done. Reboot to apply.
Double-Tap to Lock
Dynamic Stage Lite installed.
Enable Always-On Retry
Enable Grid App Switcher
Enable OTA Updates + Cleanup
Enabling OTA updates…
Enter a positive number of seconds.
Explode
Explosion
Explosion Force
Export Backups to Documents
Exported to Documents/%@
Extra Bottom
Extra Left
Extra Right
Extra Top
Extras
Failed or unsupported.
Fast Cleanup
Fast Stop
File
First page icons: %d
Font adaptation failed.
Font is too large (%d > %d bytes).
Fonts
Forget Saved State
Forgot saved Dock state.
Forgot saved state.
Free Disk
Free RAM
Friction
Gravity failed. Check the log.
Gravity started.
Hide
Hide Automation Banners
Hide Home Icon Labels
Hide Labels
Hide Labels Now
Hide New App Dots
Home columns: %d
Home Grid Spacing
Home Icon Scale %
Home rows: %d
Horizontal Accuracy (m)
Host Process
Host process
Icon Scale
Import
Import .zip / .theme Archive
Import a .ttf, .otf or .ttc font.
Import Backup Folder
Import Font
Import Style Folder
Import Theme Folder
Import Video
Imported %d backup file(s).
Imported %d key(s).
In memory for the current SpringBoard session; a respring restores Apple's recipes.
In memory for the current SpringBoard session; a respring restores stock layout and labels.
In memory for the current SpringBoard session; a respring restores stock.
In memory for the current SpringBoard session; Stop or a respring restores normal icon layout.
In memory for the current SpringBoard session; Stop or a respring restores the stock Dock.
Include Dock
Incomplete or failed. Check the log.
Initial cache
Install .tendies Pack
Install Durable Hide Labels
Install Dynamic Stage Lite
Install failed. Check the log.
Install Show Labels Hook
Installed
Installed %d wallpaper(s).
Installed wallpapers
Installing…
Installs a floating picker and app windows in SpringBoard. A respring or Stop removes them. Keep the SpringBoard RemoteCall session open while this is running.
Internal Features
Invalid coordinates.
Invalid property list; write aborted.
iOS 6 Theme
iPadOS Interface (Risky)
Label Hooks
Labels
Latitude
Launch host if needed (Maps)
Layout
Lift Siri Lock-Out
Loaded.
Location Services
Location Services turned off.
Location Services turned on.
Lock Previews Again
Lock Screen Duration
Longitude
Lunar Date
Magnitude
Makes BulletinBoard treat Face ID-protected apps as unlocked for preview settings. Opening the app still requires Face ID.
Manual/test helper. It does not inject hooks; it asks SpringBoard to pulse Face ID retry and optionally unlock. Always-On schedules timers in SpringBoard until disabled or respring.
Mark Always-On Active
Mark Always-On Inactive
Max floating apps: %d
Max pairing: %d
Min pairing (chip ID): %d
Min pairing: %d
Min quick switch: %d
Minimum values must not exceed the maximum.
Mode
Modifies launchd's disabled.plist through lara's VFS primitive. Enabling also resets the OTA catalog preference and the MobileGestalt internal flags. Reboot to apply.
Network Only
Network Speed
No latestAssetURL in com.apple.nanoregistryd.plist.
No logs yet
No original backup for this target.
No original backups found.
No override plist found.
None
Not saved
Not supervised (stock).
Not supervised; nothing to change.
Nothing installed.
Notification grouping overlay rendered in SpringBoard. Stop or a respring restores stock notifications.
Off
Only changes the IsSupervised flag and OrganizationName in CloudConfigurationDetails.plist. A device supervised by a real organization is left alone. Reopen Settings to see the result.
Operation failed. Check the log.
Options
Organization
Original backup
Original Backups
Original cache restored.
Original font restored. Respring to apply.
Other page icons: %d
Overlay
Overlay stopped.
Overlay update failed. Check the log.
Overlay updated.
Pairing Limits
Pairing override written. Respring before pairing.
Patch & Apply Font
Path
Pause
Playback
Plist backup restored.
Plist missing; activation will create it.
Position
Powercuff failed. Check the log.
Preset
Presets
Probe SpringBoard
Pulse Face ID Retry
Read Current Value
Refresh Interval
Refresh Preview
Refresh State
Refreshed.
Relayout
Relayout Dock
Reload
Reload Items
Relock pending
RemoteCall on SpringBoard is not ready.
Remove All Installed Wallpapers
Remove China Restrictions (Experimental)
Remove Duration Override
Remove failed.
Remove Lock Screen Duration
Removed.
Repair
Repair Layers
Request sent; state did not change yet. Open Settings once and retry.
Request was not sent (target unavailable).
Requesting location simulation…
Requires Apple Maps installed and set up when using Maps as the host. Only apps that respect simulated locations will use this point.
Reset All to Visible
Reset Grouping Selection
Reset Selection
Reset to 1.0
Resistance
Restore
Restore failed.
Restore failed. Check the log.
Restore failed. Respring may be needed.
Restore Label Hooks
Restore Labels
Restore Original Cache
Restore Original Digits
Restore Original Font
Restore Original Sounds
Restore Plist Backup
Restore Real Location
Restore request sent.
Restore Stock Icons
Restore Stock Layout
Restore Stock Switcher
Restored %d file(s), failed %d.
Restored %d sound(s).
Restoring real location…
Restoring…
Resume
Retry Interval
Run Once
SBX is not ready.
SBX/VFS is not ready.
Seconds
Seed failed.
Seed Phone Compatibility Index
Seeded %@ = %d.
Seeding compatibility index…
Selected Theme
Send via Preferences fallback
Sending request…
Sent; not yet saved.
Serialization failed.
Shortcuts notification setting
Show
Show Dock Labels
Show Locked App Previews
Show Shortcuts Notifications
Silence Disclosure Sounds
Silenced %d of %d sound(s).
Silencing…
Simulate Location
Simulation failed. Check the log.
Simulation started.
Spacing deltas are added to SpringBoard's defaults. Scale 100% leaves icons unchanged. In memory until respring or Restore.
Stage Strip shares the floating-window engine with Dynamic Stage Lite. Upstream keeps the visible left-edge sidebar disabled while the scene-compositing primitive is proven; this build exposes the same install/stop controls.
Stage Strip started.
Start failed. Check the log.
Start Gravity
Start Stage Strip
Starting…
Status
Stock
Stock icons restored.
Stop
Stop / Restore Icons
Stop / Restore Stock Dock
Stop / Restore Wallpaper
Stop and Clean Up
Stop Auto-Close
Stop Axon Lite
Stop failed. Check the log.
Stop incomplete; respring to clear.
Stop Overlay
Stop Stage Strip
Stopped.
Stopping…
Strip slots: %d
Style Digits
Supervised by another organization; left alone.
Supervised by another organization; left unchanged.
Supervised by lara.
Supervision
Supervision activated.
Supervision deactivated.
Swizzle Hide Labels
Swizzle Show Labels
System
System Item
Tap Refresh to read OTA daemon state.
Target
TelephonyUI cache not found.
Theme
Theme applied.
Theme apply failed. Check the log.
Theme imported.
Themes
Thermal Level
Thermal State
These are pairing protocol generations, not Apple Watch model numbers. Respring or reboot after applying so the system reloads the values.
These keys modify the MobileGestalt cache. A reboot is required. Keep a backup; enabling the iPadOS interface is risky and unsupported with an alphanumeric passcode.
This iOS version has no known Siri check.
Time Format
Today Traffic
Top Left
Top Right
Turn Location Services Off
Turn Location Services On
Tweaks
Undo
Undo Journal
Update Once
Updating…
Uptime
Use watchOS Range 99/23/10/6
Uses SpringBoard's own application controller to ask each user app to exit, skipping lara, SpringBoard and system UI services. No static addresses are used.
Value
Vertical Accuracy (m)
Video
Video imported.
Visible
Wallpaper
Weather
Weather Text
When one of the listed apps quits, SpringBoard removes its App Switcher card. Lives in SpringBoard until a respring.
Working…
Write failed. Check the log.
Writes Shortcuts' notification authorization through SpringBoard's bulletin server. Automations still run; only the banner is hidden.
Writing cache…
Writing override…
Writing…
Zero Backlight Fade
Zero Wake Animation
```

## What was ported (file map)

### Status Bar
- **StatBar** — `lara/classes/cyanide_status/statbar.{h,m}`, `StatBarView.swift`.
  Battery temp (local IOKit / remote IOKit fallback), free RAM, CPU, network speed;
  live refresh while the view is open. Stop/Forget supported.
- **NSBar** — `nsbar.{h,m}`, `NSBarView.swift`. Network speed overlay with 5 positions.
- **NiceBar Lite** — `nicebarlite.{h,m}`, `nicebarlite_traffic_counter.{h,c}`,
  `NiceBarLiteView.swift`. 5 configurable slots (custom text, system items, date/time
  format, weather text), Celsius, JSON config passed to the ObjC engine.

### Theming
- **SnowBoard Lite** — `snowboardlite.{h,m}`, `themer.{h,m}`, `sb_walk.{h,m}`,
  `map_app.{h,m}`, `SBLArchiveExtractor.{h,m}`, `Themes-iOS6.plist`,
  `SnowBoardLiteView.swift`. Local folder and `.zip`/`.theme`/`.deb` archive import,
  manifest, previews, built-in iOS 6 theme, apply in SpringBoard, restore stock.
- **LiveWP** — `livewp.{h,m}`, `LiveWPView.swift`. Video import to
  `Documents/LiveWP`, apply/pause/resume/repair/stop/swap.
- **Passcode Style (extras)** — `PasscodeStyleView.swift`. Extends lara's existing
  PasscodeView (kept untouched): per-digit photo picker, style folder import, live
  keypad preview, verified apply with rollback, backup export/import, restore, and
  discard-originals. Uses lara SBX/VFS overwrite helpers.

### System
- **Powercuff** — `powercuff.{h,m}`, `PowercuffView.swift`. off/nominal/light/moderate/heavy.
- **Location Simulator** — `location_sim.{h,m}`, `LocationSimulatorView.swift`.
  Static point, presets, host process, launch host, strict hosts, restore.
- **Location Services** — `location_services.{h,m}`, `LocationServicesView.swift`.
  On/off with wait-for-state and Preferences fallback.
- **Watch Pairing Override** — `WatchPairingOverrideView.swift`. Reads/writes the
  four NanoRegistry pairing keys, preset 99/23/10/6, clear override, seed current
  phone into `NanoRegistryPairingCompatibilityIndex.plist` with backup.
- **Call Recording Sound** — `CallRecordingSoundView.swift` + bundled silent
  payloads. Back up originals, silence, restore, status.
- **OTA Updates (Extras)** — `OTAExtrasView.swift`. Reads launchd `disabled.plist`
  status, disables/enables via lara's `ota_set_disabled`, and on enable runs the
  missing cleanup (OTA catalog prefs `SUQueryCustomerBuilds` + MobileGestalt internal
  flags zeroed). Existing lara `OTAView` remains untouched.
- **Supervision** — `SupervisionView.swift`. Activate/deactivate with organization
  name `lara`, preserves originals, backs up the plist, refuses to overwrite another
  organization, restore backup.
- **MobileGestalt Extras** — `MobileGestaltExtrasView.swift`. Adds Cyanide's extras
  on top of lara's GestaltView (untouched): disable wallpaper parallax, Green Tea
  restriction removal, iPadOS interface, internal flags, dated backups and restore
  original cache.

### Experimental / Beta and SpringBoard extras
- **Dynamic Stage Lite** — `stagestrip.{h,m}` (upstream labels the picker/windows
  "Dynamic Stage Lite"), `DynamicStageLiteView.swift`. Install/start/stop, 1-4 slots.
- **Stage Strip** — `StageStripView.swift` (shared upstream stagestrip engine; exposes
  install/stop controls with 1-4 slots; upstream sidebar flag remains at its default).
- **FastLockX Lite** — `fastlockx_lite.{h,m}`, `FastLockXLiteView.swift`. Probe, run
  once, always-on enable/disable, active/inactive, manual unlock attempt.
- **Font Overwrite/Patcher enhancements** — `font_patcher.{h,m}`,
  `FontPatcherView.swift`. On-device adaptation to system weight axes (including
  `.ttc` collections for the Lock Screen clock), extra targets (System/Italic/Mono/
  Clock), size guard, original backup and restore. lara's `FontPicker` remains
  untouched.
- **Tendies Wallpapers** — `tendies.{h,m}`, `TendiesView.swift`. Install/remove
  `.tendies` packs, bookkeeping, PosterBoard restart via lara `proclist` + `kill`.
- **Floating Dock** — `floatingdock.{h,m}`, `FloatingDockView.swift`.
- **App Switcher Grid** — `appswitchergrid.{h,m}`, `AppSwitcherGridView.swift`.
- **Locked App Previews** — `locked_previews.{h,m}`, `LockedPreviewsView.swift`.
- **Silent Automations** — `silent_automations.{h,m}`, `SilentAutomationsView.swift`.
- **Auto-Close Switcher** — `switcher_autoclose.{h,m}`, `SwitcherAutoCloseView.swift`.
- **CarPlay without Siri** — `carplay_siri.{h,m}`, `CarPlaySiriView.swift`.
- **Gravity Lite** — `gravitylite.{h,m}`, `GravityLiteView.swift`.
- **Axon Lite** — `axonlite.{h,m}`, `AxonLiteView.swift`.
- **Kill All Apps** — `killallapps.{h,m}`, `KillAllAppsView.swift`. Rewritten to use
  runtime ObjC selector probing (no static addresses/hardcoded offsets).
- **SpringBoard Materials** — `sb_materials.{h,m}`, `SpringBoardMaterialsView.swift`.
- **SpringBoard Customizer** — `sbcustomizer.{h,m}`, `SpringBoardCustomizerView.swift`.
- **SpringBoard Tweaks (journaled)** — `CYSpringBoardTweaks.{h,m}`,
  `SpringBoardTweaksView.swift` (app library, icon fly-in, new dots, wake/backlight,
  double-tap lock, lock screen duration, per-tweak undo).
- **Layout Extras** — `CYSpringBoardLayout.{h,m}`, `LayoutExtrasView.swift`.
- **Animation Speed (drag coefficient)** — `CYSpringBoardDrag.{h,m}`,
  `DragCoefficientView.swift`.

### Shared compatibility layer
- `CYRemoteCompat.{h,m}` — minimal `r_*` remote-ObjC helper subset, session
  open/close using lara's `RemoteCall`, logging (`log_user`), file-access shims
  (`cy_prepare_var_rw`, `vnode_apfs_chmod/chown` via lara APFS helpers), and
  `NSUserDefaults` keys for SnowBoard Lite.
- `CYStatusAPI.m` — C-ABI wrappers for all Swift views.
- `CyanideStatusSupport.swift` — `@_silgen_name` bindings and shared Swift helpers.
- `CyanideStatusHubView.swift` — hub NavigationStack with all sections/links and
  readiness guards.

## Build verification

```
xcodebuild -project lara.xcodeproj -scheme lara -configuration Release -sdk iphoneos   -derivedDataPath /private/var/folders/bf/h1qkc_4s2xqfxh4q2xk4wtg40000gn/T/opencode/dd_status   build CODE_SIGNING_ALLOWED=NO
```
Result: **BUILD SUCCEEDED** (arm64e, iPhoneOS 27.2 SDK, deployment target 16.0).
Bundle check: `Themes-iOS6.plist`, `StartDisclosureWithTone.m4a`,
`StopDisclosure.caf` are present in `lara.app`. Added-file scan: zero occurrences
of the banned substring, zero hardcoded address tables, zero edits to shared files.

## Notes / limitations

- Runtime behavior was not tested (no device access in this worktree).
- Status bar overlays and most SpringBoard tweaks require `mgr.rcready` (open
  SpringBoard RemoteCall session). Live overlay refresh runs while its view is open;
  reopening the view restarts the timer.
- File-backed features require `mgr.sbxready` (and `mgr.vfsready` for VFS fallback).
- `cy_sbl_import_archive` extracts archives with the ported SBLArchiveExtractor into
  a temporary directory before importing `IconBundles`.
- Font patching refuses a patched font larger than the system target, matching the
  upstream safety check; the original target is backed up in Documents/Fonts/Originals.
- Tendies restart of PosterBoard uses lara's process list and `kill(SIGKILL)`; if the
  process is not running, it is left to start normally.
- Kill All Apps has no hardcoded offsets; it probes `killApplication:`,
  `terminateWithContext:`, `exitWithReason:` or `_terminate` at runtime and reports
  if none is available.
- Existing lara tweaks (PasscodeView, FontPicker, OTAView, GestaltView, SystemColor,
  CardView, LiquidGlass) are untouched and remain the primary entry points for their
  fully-covered features; the new views add the missing Cyanide extras.


---

# Tools & JS Tweaks (port/tools)

# Cyanide tools port — integration notes

Branch: `port/tools` (based on lara-f2 v1.0.27).

All new code lives under:

- `lara/views/tweaks/cyanide/tools/` — one file per feature/tweak (UI + logic)
- `lara/classes/cyanide_tools/` — shared support (`CyanideToolsSupport.swift`) and
  the launchd `disabled.plist` batch writer (`daemon_plist.m`)

No shared files were modified. The lara target uses a
`PBXFileSystemSynchronizedRootGroup`, so all new Swift/ObjC files are compiled
automatically. `daemon_plist.m` exposes
`bool cy_daemon_plist_apply_json(const char *changes_json)` and is called from
Swift through `@_silgen_name`; no bridging-header edit is needed.

## Attribution / license

Ported feature logic and UI are derived from **Cyanide**
(https://github.com/kolbicz/Cyanide, AGPL-3.0). Both lara and Cyanide are
AGPL-3.0; keep the AGPL-3.0 license and this attribution with any distribution.
JavaScript tweak engine design and documentation come from Cyanide
(JavaScript engine contributed by **@MinePlayer16**). Daemon catalog follows
Nugget's daemon list (leminlimez/Nugget) as credited in Cyanide. Only feature /
tweak logic + UI were ported; no Cyanide exploit, offset table, krw/kexploit,
remotecall internals, SPTM/AMFI handling, or device compatibility gates were
brought over. Everything uses lara's existing primitives (`laramgr` readiness
states, VFS/SBX overwrite, `RemoteCall`, `enable_jit`, `vfs_zeropage`).

## Ported features / files

### JavaScript tweak runners
- `JSTweakParams.swift` — `@param` parser/compiler (switch/text/color/slider/number)
- `JSTweakEngine.swift` — JavaScriptCore runner, GCD timers, lara RemoteCall
  bridge (`log`, `r_class`, `r_sel`, `r_nsstr`, `r_msg2`, `r_msg2_main`,
  `r_responds`, `r_pref_num/str/bool`, allowlisted
  `dz_zero_system_file_page`), per-run generation cancel/stop
- `QuickLoaderStore.swift`, `QuickLoaderView.swift` — local `.js` slot,
  paste/import editor, generated parameter controls, run/stop/clear
- `RepoTweaksStore.swift`, `RepoTweaksView.swift` — HTTPS feed sanitizer,
  bounded fetch/download, cached scripts/values/installed versions, per-tweak
  isolated JS engines, update badges, install/uninstall/run/stop
- `JSTweakDocsView.swift` — “Build a JS Tweak” and “Set Up a Repo” docs with
  copy/share (adapted to lara)

### Installer
- `InstallerModels.swift`, `InstallerCatalog.swift` — package model, static
  catalog (new tools + lara tweak shortcuts), dynamic repo packages
- `InstallerQueue.swift` — install/uninstall queue, state apply, progress log
- `InstallerView.swift`, `InstallerPackageDetailView.swift` — package browser,
  detail, direct-tool destination router
- `InstallerQueueView.swift`, `InstallerProgressView.swift` — queue review and
  activity sheet
- `InstallerSourcesView.swift` — sources tab (add/refresh/delete/browse)

### System / file tools
- `CacheCleanerLogic.swift`, `CacheCleanerView.swift`,
  `CleanerCustomTargets.swift` — app Library/Caches + tmp scan/clean, exact
  CrashReporter roots, custom per-app targets with auto-select, large-cache
  selection
- `DaemonCatalog.swift`, `DaemonPlistStore.swift`, `DaemonManagerView.swift` —
  curated daemon groups (incl. advanced + legacy recovery), staged switches,
  save via VFS overwrite of launchd `disabled.plist`
- `PlistEditorModel.swift`, `PlistEditorView.swift` — structured plist
  viewer/editor with type editing, add/rename/delete, format preservation,
  backup-before-write and reload
- `SystemInfoLogic.swift`, `SystemInfoView.swift` — device/kernel/storage,
  battery via local IOKit with SpringBoard RemoteCall fallback, app size scan
- `HiddenSettingsView.swift` — Nugget-style hidden preference toggles written
  through lara's `setplistvalue`
- `JitCandidatesView.swift` — get-task-allow filtered JIT enabler (uses lara's
  `enable_jit`)
- `KeepAliveManager.swift`, `KeepAliveView.swift` — silent-audio keepalive with
  interruption/route/mediaservices revive (lara's Settings keepalive remains)
- `UpdateChecker.swift`, `UpdateCheckerView.swift` — lara-f2 GitHub release
  check with throttle/skip/snooze
- `AppPickerView.swift` — reusable multi/single app picker
- `FavoritesView.swift`, `SizeAnalyzerView.swift` — File Browser bookmarks and
  folder size analyzer (lara's `SantanderView`/scanner)
- `CyanideToolsView.swift` — hub screen

Deliberately **not** duplicated because lara already ships them: RemoteCall
Customizer (Performance HUD, Debug Overlay, Upside Down), Wallet Card Art
(`CardView`), 3-App Bypass (`AppsView`), App Decrypt (`DecryptView`), JIT
Enabler (`JitView`), VarClean (`VarCleanView`), MobileGestalt (`GestaltView`),
Font Overwrite (`FontPicker`), SystemColor, OTA, Screen Time, Custom Overwrite,
Whitelist, Show Hidden Icons. Installer exposes shortcuts to these screens.

## Integration snippets (optional; shared files untouched)

### 1. Add the hub to `lara/views/tweaks/TweaksView.swift`

Inside the `List` (the existing `.disabled(!mgr.dsready)` applies to all rows):

```swift
Section(header: HeaderLabel(text: "Cyanide Tools", icon: "shippingbox")) {
    NavigationLink("Cyanide Tools", destination: CyanideToolsView())
}
```

Or add individual links with explicit guards:

```swift
Section(header: HeaderLabel(text: "Cyanide Tools", icon: "shippingbox")) {
    NavigationLink("QuickLoader", destination: QuickLoaderView())
        .disabled(!mgr.rcready)
    NavigationLink("RepoTweaks", destination: RepoTweaksView())
        .disabled(!mgr.rcready)
    NavigationLink("Installer", destination: InstallerView())
    NavigationLink("Sources", destination: InstallerSourcesView())
    NavigationLink("Cache Cleaner", destination: CacheCleanerView())
        .disabled(!mgr.sbxready)
    NavigationLink("Daemon Manager", destination: DaemonManagerView())
        .disabled(!mgr.vfsready)
    NavigationLink("System Info", destination: SystemInfoView())
    NavigationLink("Plist Editor", destination: PlistEditorHomeView())
    NavigationLink("Hidden Settings", destination: HiddenSettingsView())
        .disabled(!mgr.sbxready && !mgr.vfsready)
    NavigationLink("JIT Enabler (Enhanced)", destination: JitCandidatesView())
        .disabled(!mgr.sbxready)
    NavigationLink("Keep Alive (Enhanced)", destination: KeepAliveView())
    NavigationLink("Update Checker", destination: UpdateCheckerView())
    NavigationLink("App Picker", destination: AppPickerDemoView())
    NavigationLink("File Browser Favorites", destination: FavoritesView())
    NavigationLink("Folder Size Analyzer", destination: SizeAnalyzerView())
        .disabled(!mgr.sbxready)
}
```

### 2. Optional startup hooks in `lara/lara.swift`

```swift
// Optional: update check on launch (throttled; also has a UI toggle)
UpdateCheckerLogic.shared.checkIfNeeded()

// Optional: resume enabled JS tweaks after an exploit run/foreground reinit
RepoTweaksStore.shared.seedDefaultRepos()
if UserDefaults.standard.bool(forKey: "RepoTweaksEnabled") {
    RepoTweaksStore.shared.runEnabledTweaks()
}
if UserDefaults.standard.bool(forKey: QuickLoaderStore.enabledKey) {
    QuickLoaderStore.runSavedIfAvailable()
}
```

Do not auto-fetch repo feeds at startup unless desired; the UI refreshes only
when the user taps Refresh / Add Source (safe/optional network behavior).

### 3. Optional File Browser integration for `PlistEditorView`

`PlistEditorView(path:)` is a normal SwiftUI destination. From a future
`santanderfileview` change, push it for `.plist` files when desired, e.g.:

```swift
NavigationLink("Open in Plist Editor", destination: PlistEditorView(path: item.path))
```

### 4. Optional localization keys

New UI strings are wrapped in `L(...)` where dynamic. To localize, add matching
keys to `en.lproj/zh-Hans.lproj/zh-Hant.lproj/Localizable.strings`; English
fallback works without edits. Key examples: `"Status"`, `"Parameters"`,
`"Actions"`, `"Installed"`, `"Not installed"`, `"Running"`, `"Stopped"`,
`"Refresh All Sources"`, `"Add Source"`, `"Save Parameters"`, `"Run Script"`,
`"Stop"`, `"Queue"`, `"Cache Cleaner"`, `"Daemon Manager"`, `"System Info"`,
`"Plist Editor"`, `"Hidden Settings"`, `"Keep Alive"`, `"Update Checker"`.

### 5. Credits addition (optional)

Add to `CreditsView.swift` if desired: **kolbicz / Cyanide** — tools, installer,
cleaner, daemon manager, JS tweak runner and plist editor ported (AGPL-3.0);
**MinePlayer16** — JavaScript tweak engine design; **leminlimez / Nugget** —
daemon list reference.

## Build verification

```
xcodebuild -project lara.xcodeproj -scheme lara -configuration Release \
  -sdk iphoneos -derivedDataPath <temp> build CODE_SIGNING_ALLOWED=NO
```

Status: **BUILD SUCCEEDED** (Release, iphoneos, no code signing).
No added file/comments/strings contain the banned legacy exploit name.


---

# Fluidity animation speed (port/fluid)

# Fluidity animation-speed port (branch `port/fluid`)

Ported feature/tweak logic and UI only from **Fluidity**
(https://github.com/RomashkaTea/Fluidity, GPL-3.0) to lara-f2. No Fluidity
exploit, kernel read/write, KASLR, worker I/O, offset tables, or RemoteCall
internals were ported. The feature runs entirely on lara's existing
`RemoteCall` primitives (`mgr.sbProc`, the existing SpringBoard RemoteCall
session; `remote_getClass` / `remote_sel` / `remote_msg` / `RemoteCall`
`doStable` / `RemotePointer`).

## Added files

- `lara/classes/fluidity/FluidityAnimationController.swift`
  - `FluidityAnimationSpec`: key lists, speed clamping, number formatting.
  - `FluidityAnimationController`: apply / read / reset state, persistence of
    captured stock values, log accumulation, UI status.
  - `FluidityRemoteSession`: minimal remote-ObjC helper using lara's existing
    `RemoteCall` C helpers. It allocates one small scratch buffer in SpringBoard
    via `doStable(malloc)` and writes strings into it with `RemotePointer`
    (`setString:`), then creates `NSString` with `+stringWithUTF8String:`.
- `lara/views/tweaks/fluidity/FluidityTweakView.swift`
  - lara-style `List` / `Section` / `HeaderLabel` UI with `@ObservedObject mgr`,
    `L()` / `LF()` strings, open/close speed sliders + numeric text fields,
    Enable toggle, Sync Home Screen & Wallpaper toggle, Apply to SpringBoard,
    Reset to Stock, Read Current Values, status row, log sheet, current-value
    disclosure, saved-stock-values section, and RemoteCall status/init row.
  - Settings persist in `UserDefaults` via `@AppStorage`:
    `fluidityEnabled`, `fluidityOpenSpeed`, `fluidityCloseSpeed`,
    `fluiditySyncHome` (defaults: `true`, `0.70`, `0.70`, `true`).
  - Captured stock response strings persist under
    `fluidityBaselineValues` (`[String: String]`), used by Reset.

## Exact SpringBoard logic (matches Fluidity `RCDuoApplyAnimationSpeed`)

Target process: **SpringBoard** (`mgr.sbProc`, initialized by lara with
`rcinit(process: "SpringBoard", migbypass: false)`).

1. Resolve `objc_getClass("SBAppSwitcherDomain")` in SpringBoard.
2. Call `+[SBAppSwitcherDomain rootSettings]`.
3. Call `-[rootSettings valueForKey:@"animationSettings"]` to get
   `SBFluidSwitcherAnimationSettings`.
4. For each base key below, use key path `<key>.response`:
   - Open group (`openSpeed`):
     `homeGestureCenterRowZoomUpSettings`, `homeGestureEdgeRowZoomUpSettings`,
     `zoomUpSettings`, `genieFullScreenCenterRowZoomUpSettings`,
     `genieFullScreenEdgeRowZoomUpSettings`, `genieWindowedZoomUpSettings`,
     `centerZoomSettings`, `launchAppFromSwitcherSettings`,
     `iconFadeInSettings`.
   - Close group (`closeSpeed`):
     `homeGestureBottomRowZoomDownLayoutSettings`,
     `homeGestureBottomRowZoomDownPositionSettings`,
     `homeGestureBottomRowZoomDownScaleSettings`,
     `homeGestureTopRowZoomDownLayoutSettings`,
     `homeGestureTopRowZoomDownPositionSettings`,
     `homeGestureTopRowZoomDownScaleSettings`,
     `homeGestureSmallWidgetZoomDownLayoutSettings`,
     `homeGestureSmallWidgetZoomDownPositionSettings`,
     `homeGestureSmallWidgetZoomDownScaleSettings`,
     `homeGestureMediumWidgetZoomDownLayoutSettings`,
     `homeGestureMediumWidgetZoomDownPositionSettings`,
     `homeGestureMediumWidgetZoomDownScaleSettings`,
     `homeGestureLargeWidgetZoomDownLayoutSettings`,
     `homeGestureLargeWidgetZoomDownPositionSettings`,
     `homeGestureLargeWidgetZoomDownScaleSettings`,
     `iconZoomDownSettings`, `switcherToHomeSettings`,
     `switcherZoomDownIconFadeOutSettings`.
   - Home sync group (`homeSpeed = (openSpeed + closeSpeed) * 0.5`):
     `homeScreenScaleSettings`, `homeScreenOpacitySettings`,
     `wallpaperScaleSettings`, `floatingDockIconFadeSettings`.
     Skipped entirely when `syncHome == false`.
5. Speed clamping (`FluidityAnimationSpec.clampSpeed`): NaN or `<= 0` -> `1.0`;
   `< 0.15` -> `0.15`; `> 3.0` -> `3.0`. Number strings are formatted with
   `%.17g` in POSIX locale, matching Fluidity's `snprintf`.
6. Apply semantics:
   - `enabled == false`: skip entirely (success, no changes).
   - Create `NSDecimalNumber` speed objects with
     `+[NSDecimalNumber decimalNumberWithString:]` from `NSString`
     `+stringWithUTF8String:` strings.
   - For each key path: `-[settings valueForKeyPath:]` -> `-stringValue` ->
     `+[NSDecimalNumber decimalNumberWithString:]` ->
     `-[NSDecimalNumber decimalNumberByDividingBy:]` with the group's speed ->
     `-[settings setValue:forKeyPath:]` with the divided decimal.
   - Missing/nil key paths are skipped (counted in `skipped`), matching
     Fluidity's skip behavior.
   - Stock strings are captured before division for Reset. Partial progress is
     also captured on failure so Reset can restore already-updated keys.
7. Read semantics: same `SBAppSwitcherDomain` -> `rootSettings` ->
   `animationSettings` path; reads every `<key>.response` via `valueForKeyPath:`
   + `stringValue`, returning found/missing counts and displaying values.
8. Reset semantics: restores the saved stock strings through
   `+[NSDecimalNumber decimalNumberWithString:]` + `setValue:forKeyPath:` on the
   same `animationSettings` object, without respring. If no stock values have
   been captured yet, Reset is disabled and the log notes to apply/read once
   or reboot/respring.

No hardcoded offsets, no device/build compatibility gates, no SPTM/AMFI code,
and none of the restricted upstream exploit-name tokens appear in any added
file, comment, or string.

## Required integration snippets (shared files intentionally untouched)

### 1. `lara/views/tweaks/TweaksView.swift`

Add inside the `SpringBoard` section (after `SpringBoard Customizer`):

```swift
NavigationLink("Fluidity", destination: FluidityTweakView(mgr: mgr))
    .disabled(!mgr.rcready)
```

The view itself also shows RemoteCall status and an `Initialize RemoteCall`
button when `mgr.rcready` is false and `mgr.dsready` is true.

### 2. Bridging header

**No `lara-Bridging-Header.h` edit is required.** The implementation is pure
Swift and uses only symbols already exposed by the existing
`#import "RemoteCall.h"` (`remote_getClass`, `remote_sel`, `remote_msg`,
`RemoteCall`, `RemotePointer`, `doStable`). If the logic is later moved to
Objective-C, add `#import "fluidity/FluidityAnimationController.h"` to the
bridging header then.

### 3. Localization keys

All keys below are passed through `L()` / `LF()` or `HeaderLabel` (which calls
`L()`). Add them to `lara/en.lproj/Localizable.strings` (English value = key)
and translate in `lara/zh-Hans.lproj/Localizable.strings` /
`lara/zh-Hant.lproj/Localizable.strings`:

```text
"1.00x = stock. Lower values make app open/close animations slower and smoother; higher values make them faster. Range 0.15x–3.00x. Settings are saved automatically."
"App Animation Speed"
"Applied to SpringBoard (%d updated, %d skipped)."
"Applies live to SpringBoard via RemoteCall without respring. Each apply divides SpringBoard's current response values by the chosen speed; use Reset to restore the stock values captured on first apply."
"Apply"
"Apply to SpringBoard"
"Applying settings…"
"Clear Saved Stock Values"
"Close Animation Speed"
"Disabled — nothing was changed."
"Done"
"Enable"
"Failed: %@"
"Fluidity"
"Fluidity Log"
"Fluidity uses lara's existing SpringBoard RemoteCall session and applies settings live without respring."
"Initialize RemoteCall"
"No Log Yet"
"No saved stock values yet. Apply once to capture them, or reboot/respring."
"Not initialized"
"Open Animation Speed"
"Read Current Values"
"Read SpringBoard values (%d found, %d missing)."
"Read Values"
"Reading SpringBoard values…"
"Ready."
"RemoteCall"
"RemoteCall is not initialized. Initialize SpringBoard RemoteCall first."
"Reset Data"
"Reset to Stock"
"Restored stock values (%d restored, %d skipped)."
"Restoring stock values…"
"Run an apply, reset, or read to generate logs."
"Saved Stock Values"
"Saved stock values cleared."
"SpringBoard RemoteCall"
"SpringBoard Response Values (%d)"
"Status"
"Stock response values are captured the first time you apply or read and are used by Reset to restore SpringBoard without respringing."
"Sync Home Screen & Wallpaper"
"View Log"
```

Suggested zh-Hans / zh-Hant values:

| Key (English) | zh-Hans | zh-Hant |
| --- | --- | --- |
| `1.00x = stock. Lower values make app open/close animations slower and smoother; higher values make them faster. Range 0.15x–3.00x. Settings are saved automatically.` | 1.00x = 默认。数值越低，应用打开/关闭动画越慢越顺滑；数值越高越快。范围 0.15x–3.00x。设置会自动保存。 | 1.00x = 預設。數值越低，App 開啟/關閉動畫越慢越順暢；數值越高越快。範圍 0.15x–3.00x。設定會自動儲存。 |
| `App Animation Speed` | 应用动画速度 | App 動畫速度 |
| `Applied to SpringBoard (%d updated, %d skipped).` | 已应用到 SpringBoard（更新 %d 项，跳过 %d 项）。 | 已套用到 SpringBoard（更新 %d 項，略過 %d 項）。 |
| `Applies live to SpringBoard via RemoteCall without respring. Each apply divides SpringBoard's current response values by the chosen speed; use Reset to restore the stock values captured on first apply.` | 通过 RemoteCall 实时应用到 SpringBoard，无需注销。每次应用会将 SpringBoard 当前的响应值除以所选速度；使用“重置”恢复首次应用时捕获的默认值。 | 透過 RemoteCall 即時套用到 SpringBoard，無需登出。每次套用會將 SpringBoard 目前的回應值除以所選速度；使用「重設」還原首次套用時擷取的預設值。 |
| `Apply` | 应用 | 套用 |
| `Apply to SpringBoard` | 应用到 SpringBoard | 套用到 SpringBoard |
| `Applying settings…` | 正在应用设置… | 正在套用設定… |
| `Clear Saved Stock Values` | 清除已保存的默认值 | 清除已儲存的預設值 |
| `Close Animation Speed` | 关闭动画速度 | 關閉動畫速度 |
| `Disabled — nothing was changed.` | 已禁用——未更改任何内容。 | 已停用——未變更任何內容。 |
| `Done` | 完成 | 完成 |
| `Enable` | 启用 | 啟用 |
| `Failed: %@` | 失败：%@ | 失敗：%@ |
| `Fluidity` | Fluidity | Fluidity |
| `Fluidity Log` | Fluidity 日志 | Fluidity 日誌 |
| `Fluidity uses lara's existing SpringBoard RemoteCall session and applies settings live without respring.` | Fluidity 使用 lara 现有的 SpringBoard RemoteCall 会话，实时应用设置而无需注销。 | Fluidity 使用 lara 現有的 SpringBoard RemoteCall 工作階段，即時套用設定而無需登出。 |
| `Initialize RemoteCall` | 初始化 RemoteCall | 初始化 RemoteCall |
| `No Log Yet` | 暂无日志 | 尚無日誌 |
| `No saved stock values yet. Apply once to capture them, or reboot/respring.` | 尚未保存默认值。请先应用一次以捕获，或重启/注销。 | 尚未儲存預設值。請先套用一次以擷取，或重新啟動/登出。 |
| `Not initialized` | 未初始化 | 未初始化 |
| `Open Animation Speed` | 打开动画速度 | 開啟動畫速度 |
| `Read Current Values` | 读取当前值 | 讀取目前值 |
| `Read SpringBoard values (%d found, %d missing).` | 已读取 SpringBoard 值（找到 %d 项，缺失 %d 项）。 | 已讀取 SpringBoard 值（找到 %d 項，缺少 %d 項）。 |
| `Read Values` | 读取值 | 讀取值 |
| `Reading SpringBoard values…` | 正在读取 SpringBoard 值… | 正在讀取 SpringBoard 值… |
| `Ready.` | 就绪。 | 就緒。 |
| `RemoteCall` | RemoteCall | RemoteCall |
| `RemoteCall is not initialized. Initialize SpringBoard RemoteCall first.` | RemoteCall 未初始化。请先初始化 SpringBoard RemoteCall。 | RemoteCall 未初始化。請先初始化 SpringBoard RemoteCall。 |
| `Reset Data` | 重置数据 | 重設資料 |
| `Reset to Stock` | 重置为默认 | 重設為預設 |
| `Restored stock values (%d restored, %d skipped).` | 已恢复默认值（恢复 %d 项，跳过 %d 项）。 | 已還原預設值（還原 %d 項，略過 %d 項）。 |
| `Restoring stock values…` | 正在恢复默认值… | 正在還原預設值… |
| `Run an apply, reset, or read to generate logs.` | 运行应用、重置或读取以生成日志。 | 執行套用、重設或讀取以產生日誌。 |
| `Saved Stock Values` | 已保存的默认值 | 已儲存的預設值 |
| `Saved stock values cleared.` | 已清除保存的默认值。 | 已清除儲存的預設值。 |
| `SpringBoard RemoteCall` | SpringBoard RemoteCall | SpringBoard RemoteCall |
| `SpringBoard Response Values (%d)` | SpringBoard 响应值（%d） | SpringBoard 回應值（%d） |
| `Status` | 状态 | 狀態 |
| `Stock response values are captured the first time you apply or read and are used by Reset to restore SpringBoard without respringing.` | 首次应用或读取时会捕获默认响应值，重置时会用其恢复 SpringBoard，无需注销。 | 首次套用或讀取時會擷取預設回應值，重設時會用其還原 SpringBoard，無需登出。 |
| `Sync Home Screen & Wallpaper` | 同步主屏幕与壁纸 | 同步主畫面與桌布 |
| `View Log` | 查看日志 | 查看日誌 |

### 4. Credits

Add to `lara/views/app/settings/CreditsView.swift`:

```swift
LinkCreditCell(name: "RomashkaTea", description: "Fluidity animation speed tweak (GPL-3.0)", url: "https://github.com/RomashkaTea") {
    LinkCreditIcon(url: "https://github.com/RomashkaTea.png")
}
```

Attribution / license note: the animation-speed key lists, division algorithm,
UI layout, and defaults are derived from **Fluidity** by RomashkaTea
(https://github.com/RomashkaTea/Fluidity), licensed **GPL-3.0**. lara is
licensed **AGPL-3.0**. This port is a derivative of Fluidity's feature logic;
keep the Fluidity attribution, license notice, and corresponding source
available when distributing builds that include it. The remote-call helper in
`FluidityAnimationController.swift` is original code written for lara on top of
lara's existing `RemoteCall` primitives, not copied from Fluidity's
`remotecall` internals.

## Build verification

- Base branch built clean: Release `iphoneos`, `CODE_SIGNING_ALLOWED=NO`,
  separate derived data path.
- With the two new files in the worktree (and a temporary local link in
  `TweaksView.swift` to defeat whole-module dead stripping), the same build
  succeeded and the binary contained the new markers (`ANIM_SPEED PASS`,
  `SBAppSwitcherDomain`, `animationSettings`, open/close/home key paths,
  `decimalNumberByDividingBy:`, `setValue:forKeyPath:`, `Apply to SpringBoard`).
  The temporary `TweaksView.swift` edit was reverted; shared files remain
  untouched in the commit.
- Restricted upstream exploit-name token check over the added files: zero matches.

---

# Cylinder (port/cylinder)

Ported from **Cylinder-Reborn** by Ryan Nair (`ryannair05/Cylinder-Reborn`, branch
`master`, MIT) — originally Cylinder by Reed Weichler (`rweichler`) — plus the
bundled Lua effect scripts (credited to Beta382, JGTweaks, KnifeOfPi, Qaanol,
ViktorX11, cylgom, gertab, r_idn, rweichler, supermamon and contributors).
Only feature/tweak logic, the bundled Lua scripts and UI were ported. **No
Cylinder substrate/Theos hook runtime, jailbreak code, krw/remotecall/exploit
code, or offset/compat gates are included.** SpringBoard access goes only
through lara's existing `RemoteCall` primitive and the existing Cyanide Home
`CHRemote` (`ch_r_*`) helper layer; file writes use lara's existing
`lara_overwritefile` (sbx/VFS).

## Files

All new files live under `lara/classes/cylinder/` and
`lara/views/tweaks/cylinder/` (auto-included by the Xcode synchronized root
group; no `project.pbxproj` or bridging-header edit needed):

- `lara/classes/cylinder/CLPageModel.{h,m}` — pure model of Cylinder's
  `CylinderPageContext` staged/committed/dirty transform/position/alpha
  semantics and synthetic icon grid (page + icons, row/column, max_icons/
  max_columns/max_rows).
- `lara/classes/cylinder/CLLuaView.{h,m}` — port of `lua_UIView.m`: Lua
  view/layer metatable (`rotate`, `translate`, `scale`, `alpha`, `x/y`,
  `width/height`, `center()`, `layer.x/y/width/height/transform`, `page[i]`,
  `#page`, `subviews(page)`, `row/column`, `max_*`, `BASE_TRANSFORM`,
  `PERSPECTIVE_DISTANCE`).
- `lara/classes/cylinder/CLLuaRuntime.m` + `CylinderLua.h` — port of
  `luastuff.m` onto embedded **Lua 5.5.1**: sandboxed libraries (no io/package,
  dangerous os functions removed), relative `dofile`/`loadfile` environment,
  `print`/`popup` capture, per-frame script execution, failing-script removal,
  randomized mode, validation API. Flat C API consumed by Swift via
  `@_silgen_name` (no bridging-header edit).
- `lara/classes/cylinder/lua_embed/` — Lua 5.5.1 source (single translation
  unit `CLOneLuaLib.c` + headers/source fragments; MIT license in
  `LICENSE_Lua_MIT.txt`).
- `lara/classes/cylinder/CylinderBundledScripts.json` — all 75 Lua files from
  Cylinder-Reborn `scripts/` (62 effect scripts + include helpers + EXAMPLE),
  extracted at runtime to `Application Support/Cylinder/bundled/` preserving
  folder/include layout. (README says 53 scripts; upstream master currently
  has 62 effect scripts.)
- `lara/classes/cylinder/CLSpringBoardBridge.{h,m}` — RemoteCall bridge on
  `CHRemote` (`ch_r_class`/`ch_r_sel`/`ch_r_dlsym_call`): probes Cylinder's
  SpringBoard hook points via `class_getInstanceMethod`/
  `method_getImplementation`; installs/restores
  `-[SBFolderView iconVisibilityHandling]` -> `NO` by substituting
  `-[NSObject isProxy]`'s existing IMP via `method_setImplementation` (verified
  readback, journaled per SpringBoard pid/boot session).
- `lara/classes/cylinder/LICENSE_Cylinder_MIT.txt`,
  `LICENSE_Lua_MIT.txt`, `NOTICE_Cylinder.txt` — MIT notices and full credits
  (ryannair05, rweichler, script contributors, Lua) for Settings → Credits
  wiring (bundled into the app).
- `lara/views/tweaks/cylinder/CylinderTweaksView.swift` — hub (enable,
  randomize, selected summary, links, credits/license).
- `lara/views/tweaks/cylinder/CylinderCatalog.swift` — bundled catalog
  extraction, user-script scan (`Documents/Cylinder`, `/Library/Cylinder`),
  VFS import of `/Library/Cylinder` scripts, script validation (broken map).
- `lara/views/tweaks/cylinder/CylinderPrefs.swift` — enabled/randomized/ordered
  selected effects/formulas/selectedFormula (classic `effect`/`effectFolder`
  dicts; exports `com.ryannair05.cylinder` plist dictionary).
- `lara/views/tweaks/cylinder/CylinderEffectsView.swift` — ordered multi-select
  effects list grouped by author, selection order badges, Clear, Validate All,
  VFS import, search, broken indicator.
- `lara/views/tweaks/cylinder/CylinderFormulasView.swift` — create/apply/delete
  named formulas from the current selection.
- `lara/views/tweaks/cylinder/CylinderScriptViewerView.swift` — script source
  viewer + one-frame validator.
- `lara/views/tweaks/cylinder/CylinderPreviewView.swift` — in-app interactive
  page preview: runs selected real Lua scripts through embedded Lua 5.5.1 on a
  synthetic 4×6 page (slider/animate/center/reset/seed), shows errors and
  `print()`/`popup()` output.
- `lara/views/tweaks/cylinder/CylinderSpringBoardBridge.swift` +
  `CylinderSpringBoardView.swift` — RemoteCall readiness/init, hook-point
  probe table, visibility hook install/restore, prefs plist write to
  `/var/mobile/Library/Preferences/com.ryannair05.cylinder.plist`, and an
  explicit limitations/hook-points section.

## What works (verified)

- Embedded Lua 5.5.1 runtime compiled into the app (arm64e build succeeds).
- All **62 bundled effect scripts** load and run one synthetic frame cleanly in
  a host test of the exact `CLPageModel`/`CLLuaView`/`CLLuaRuntime` sources
  (`validate: 62 total, 0 failed`); `dofile("include/...")` and
  `dofile("../rweichler/include/...")` resolve; `print`/`popup` captured; a
  failing script is logged and removed (`alive=0`, error recorded).
- Effect catalog + extraction, ordered multi-selection, formulas, prefs
  persistence, validation, script viewer, and the live in-app Lua page preview.
- SpringBoard RemoteCall probe + the visibility-hook install/restore via
  existing `RemoteCall` IMP substitution (journaled; no exploit/offset code).
- Prefs plist export via lara's existing `sbx`/`vfs` write path when ready.
- Build: `xcodebuild -project lara.xcodeproj -scheme lara -configuration Release
  -sdk iphoneos -derivedDataPath <temp> build CODE_SIGNING_ALLOWED=NO` →
  `** BUILD SUCCEEDED **`. Built `lara.app` contains
  `CylinderBundledScripts.json`, `LICENSE_Cylinder_MIT.txt`,
  `LICENSE_Lua_MIT.txt`.

## Limitation: live SpringBoard page-swipe animation is NOT applied

Cylinder's tweak hooks SpringBoard (`SBFolderView`/`SBIconListView`/`SBIconView`/
`SBFluidSwitcherViewController`) and runs Lua inside SpringBoard on every page
scroll frame. lara's existing primitives are `RemoteCall` (call existing
functions, read/write remote memory, substitute an IMP with another existing
IMP) plus VFS/sbx file writes. There is **no persistent code-injection or
dylib-loading primitive into SpringBoard**, and the embedded Lua runtime lives
in lara's process, not SpringBoard's. Substituting IMPs with existing functions
cannot express the per-frame scroll callback. The SpringBoard screen therefore
does not pretend to apply animation; it probes the hook points and installs
only the one supporting hook expressible today (`iconVisibilityHandling` ->
`SBIconVisibilityHandlingNone`), clearly labelled as supporting-only.

Exact hook points an in-SpringBoard runtime needs (all probed in-app):

- `SBFolderView -scrollViewDidScroll:` — run Lua per visible page; modern path
  `-getLeadingVisiblePageIndex:trailingVisiblePageIndex:`,
  `-iconListViewForPageIndex:`, `-_scrollOffsetForPageAtIndex:`; legacy path
  walks `SBIconScrollView` subviews (`SBIconListView`).
- `SBIconListView -willRemoveSubview:`, `-didAddSubview:`,
  `-setIconsNeedLayout` — attach/detach icon entries, restore before layout.
- `SBFolderView -iconVisibilityHandling` /
  `-updateVisibleColumnRangeWithTotalLists:columnsPerList:iconVisibilityHandling:`
  — keep offscreen icons visible while transformed (the visibility hook above).
- `SBIconView -prepareToCrossfadeImageWithView:anchorPoint:options:` /
  `-cleanupAfterCrossfade` — crossfade/flying-icon hand-back.
- `SBFluidSwitcherViewController
  -_temporarilyHideMatchMovedZoomDownAnimationViewAnimated:` — hand-back hide.
- `SpringBoard -applicationDidFinishLaunching:` — defer Lua init until
  `UIScreen` is valid.
- Darwin notification `com.ryannair05.cylinder/settingsChanged` — reload prefs
  and scripts.
- Scripts directory `/Library/Cylinder` (`folder/name.lua`, relative
  `include/` via `dofile`); `performWhenScrollingEndsUsingBlock:` added on
  `SBFolderView` (iOS 11+) for scroll-end cleanup.

Preview geometry is a synthetic 4×6 grid (390×844) with CATransform3D corner
projection approximating UIKit frames; scripts that depend on exact
SpringBoard icon/layout frames may differ slightly in preview.

## Integration snippets (shared files untouched)

Add to `lara/views/tweaks/TweaksView.swift` (SpringBoard section, alongside
Fluidity, or under Cyanide Ports):

```swift
NavigationLink("Cylinder", destination: CylinderTweaksView(mgr: mgr))
    .disabled(!mgr.dsready)
```

No bridging-header change is required (`CylinderLuaAPI.swift` /
`CylinderSpringBoardBridge.swift` bind the C API with `@_silgen_name`; the
bridge uses the already-imported `CHRemote` functions). No `project.pbxproj`
change is required (synchronized group). New UI strings use `L()` and fall
back to English; no localization file edits were made. Optional credits row
for `lara/views/app/settings/CreditsView.swift`:

```swift
LinkCreditCell(name: "Ryan Nair / Reed Weichler", description: "Cylinder-Reborn (MIT)", url: "https://github.com/ryannair05/Cylinder-Reborn") {
    LinkCreditIcon(url: "https://github.com/ryannair05.png")
}
```

## License / credits

Cylinder-Reborn and Cylinder are MIT: Copyright (c) 2014 Reed Weichler,
Copyright (c) 2021-2026 Ryan Nair. Embedded Lua 5.5.1 is Copyright © 1994-2026
Lua.org, PUC-Rio, MIT.

Upstream credits (also in `lara/classes/cylinder/NOTICE_Cylinder.txt`, copied
into the app bundle, ready for the device agent to wire into Settings →
Credits):

- **Ryan Nair (ryannair05)** — Cylinder-Reborn maintainer —
  https://github.com/ryannair05
- **Reed Weichler (rweichler)** — original Cylinder author —
  https://github.com/rweichler
- **Bundled Lua effect script contributors**: Beta382, JGTweaks, KnifeOfPi,
  Qaanol, ViktorX11, cylgom, gertab, r_idn, rweichler, supermamon, and any
  other contributors whose scripts are included in
  `CylinderBundledScripts.json` (each script retains its own header comments).
- **Lua 5.5.1** — Lua.org, PUC-Rio — https://www.lua.org

The Cylinder hub's "Credits & License" section already shows these credits
in-app. Full MIT texts are in `lara/classes/cylinder/LICENSE_Cylinder_MIT.txt`
and `LICENSE_Lua_MIT.txt`; the structured notice with suggested
`LinkCreditCell` wiring for `CreditsView.swift` is
`lara/classes/cylinder/NOTICE_Cylinder.txt` (all three are bundled into the
app).

## Verification notes

- Restricted upstream exploit-name token check over added files: zero matches.
- No hardcoded kernel/process offsets, SPTM/AMFI references, or compatibility
  gates in added files.
- Shared files (`TweaksView.swift`, `lara.swift`, `lara-Bridging-Header.h`,
  localization, `README.md`, `project.pbxproj`) unchanged.

## v1.0.30 integration

- Merged `port/cylinder` (commit `6883a8d`) into `main` for v1.0.30.
- Added the **Tweaks → SpringBoard → Cylinder** hub link with the `mgr.dsready` readiness guard.
- Wired Cylinder-Reborn credits into built-in **Settings → Credits** (`ryannair05`,
  `rweichler`, script contributors `Beta382`, `JGTweaks`, `KnifeOfPi`, `Qaanol`,
  `ViktorX11`, `cylgom`, `gertab`, `r_idn`, `supermamon`, and embedded Lua 5.5.1) plus the
  MIT license notice text. License/notice files remain bundled in `lara.app`.
- Limitation unchanged and stated in-app/README: live SpringBoard per-frame Lua animation is
  not applied with current RemoteCall-only primitives; hook-point probing/visibility hook,
  catalog, prefs, script viewer and in-app Lua preview are available.

---

# Full Terminus runtime port (branch port/terminus-full, v1.1.0 build 43 ready)

Reference: Revealer-team/Terminus latest main `ab98ffe002422df52f26d3480f6e839ac982f51f`
(checked after `e7814d9`: `223661d` restore socket KRW/selectRuntimePrimitives and
`ab98ffe` dynamic RemoteCall layouts + 42-bit MTE socket tags; no changes to transport,
host_statistics64 relay, zero/max/exact carriers or bulk algorithms since e7814d9).

## What is now real (not bookkeeping)
- `lara/kexploit/terminus_runtime/` embeds the real Terminus runtime adapted to lara's
  signed profile fields (no machine/build gates, no hardcoded kernel offsets):
  - `terminus_hwx_layout.{h,m}`: dynamic HWX PlanarMap/symbol/relocation layout resolver
    (native/generic read, maximum write, exact write, zero maps, redirect descriptors).
  - `terminus_target.{h,m}`: profile-derived target plan; selects the Terminus carrier
    template set from the signed 18-family catalog (size + SHA-256 verified), including
    the redirect S9/S10/S11 `zero_h18_template` two-map plan override and native H12/H13
    read graphs. Logs plan overrides.
  - `terminus_transport.{h,m}`: Terminus transport with clone/direct loads, retries,
    delayed unload tickets, admission/quiesce/drain, cleanup-context retention.
  - `terminus_ane_read.m`: real `host_statistics64` copyout read relay (HOST_VM_INFO64
    control/data freeze, prime, decode +0x48/+0x90, six-word exact/composed restore,
    verification and retry, control re-arm).
  - `terminus_ane_write.m`: real zero/max/exact write carriers (one/two-map zero +
    redirect scratch procedure, maximum carrier, composed zero+max exact, direct exact
    graph with 82-field scratch context, verification/rollback in ANE buffer writes).
  - `terminus_bulk.m`: real acknowledged dual-cache bulk read/RMW session using signed
    profile `bulk_read_*` control/data/flavor/count + ack control/data/flavor/count,
    pointer acknowledgement polling, observed writes with rollback, ordered teardown.
  - `terminus_api.m`: serialized C API, cleanup retention/retry, counters, `tr_selftest`.
- `offsets_profile.{h,m}`: parses and validates the sealed 18-family `templates` catalog
  (canonical catalog SHA-256 + every selected binding membership + size/SHA-256).
- `libkrw.m`: Terminus runtime is initialized before proc walk/socket setup from the
  verified slide; legacy F2 ANE models/connections are released before Terminus transport
  loads. All ANE-direct/bulk reads/writes route through Terminus runtime; the persistent
  socket carrier serves general reads/writes after setup. No stub path remains.

## Selection / fallback rules
1. **Terminus runtime first** whenever the signed profile validates (sealed catalog +
   target/geometry invariants + transport/templates). Proc walk and socket setup reads use
   the real acknowledged dual-cache bulk session.
2. **Persistent socket carrier primary** on profiles with complete socket/PTOV globals
   (39-bit or 42-bit, legacy or redirect geometry, matching latest Terminus
   `socketCompatible`). Default 24A435 uses Terminus runtime + bulk setup reads, then
   socket carrier for RemoteCall/PE/NSBar; ANE runtime is retained for fallback/selftest
   (quiesced after activation). MTE socket-active mode releases the ANE runtime and latches
   lara's carrier-only mode.
3. **ANE-direct primary** when socket globals are absent/incomplete (A12X exception) or
   when forced with `-terminusdirect` / `-terminusbulk`: real read relay + zero/max/exact
   carriers. Forced direct uses a temporary bulk session for fast proc-walk init then ends
   it so public reads use the relay; `-terminusbulk` keeps the acknowledged RMW session open.
4. **Safe fallbacks (explicitly logged)**:
   - socket setup failure -> Terminus ANE-direct relay/zero/max/exact fallback;
   - Terminus runtime init failure on 39-bit non-MTE -> legacy F2 sel0/23-op path reopened
     with explicit `TERMINUS_INIT_FAIL ... legacy F2 fallback` log;
   - wide-VA/MTE Terminus init failure -> fail closed `-16` (no unsafe legacy DMA).
5. **Pacing**: restored Terminus defaults (`KRWPendingUnloadHighWater=4`,
   `KRWUnloadDelayNS=1500ms`), fixed unload-ticket lock (synchronizes on held-object array,
   not `self`, so unloads progress while a load retries), and added slot-aware drain on
   ANE code 54 (`no ANE resources`) before retry. Cleanup retains context on incomplete
   teardown and retries on next init/fini.

## Proc-list walk optimization
- `libkrw.m` and `utils.m procbypid` now try the signed-profile XNU PID hash descriptor
  (`socket_pid_hash_descriptor`, PID mix + bucket walk with `link-0x40` PID check) as a
  direct self/target proc anchor before walking allproc/kernproc.
- Fallback `krw_proc_from_head` no longer reads `p_name` for every non-matching process
  (removed 4 bulk/model window retargets per process), logs only every 64 entries, and
  logs `PROC_ANCHOR ... duration_ms=` / `PROC_WALK ... duration_ms=`.
- Proc walk runs inside the real Terminus bulk session (socket/default and forced-direct
  temp session), so reads are host_statistics64 cache copyouts rather than per-kread ANE
  model loads. Target: sub-second hash anchor; fallback list walk bounded by 2 reads/proc.
- Static verification only for the new proc-anchor path (device agent to measure on 24A435;
  timing logs are emitted in `lara_autorun.log`).

## Static verification (final branch build)
- `xcodebuild -project lara.xcodeproj -scheme lara -configuration Release -sdk iphoneos
  -derivedDataPath /tmp/lara_port_terminus_full_dd_final build CODE_SIGNING_ALLOWED=NO`
  -> **BUILD SUCCEEDED**; Info.plist `1.1.0` (43); 18 sealed `*_template.hwx` bundled.
- Binary markers: `[terminus]`=15, `SEALED_TEMPLATE catalog verified`=2,
  `carrier plan overrides`=1, `ANE_DIRECT forced`=1, `terminus selftest`=1,
  `bulk session begin`=3; `darksword`=0; literal `\n`=0; debug logs
  (`schedule unload`/`unload done`/`read relay target`/`zero64 result`/`max64 result`)
  all 0.
- No hardcoded offsets/compat gates added; no SPTM/AMFI writes; credits/licenses unchanged
  (Terminus GPL-3.0/NOTICE preserved).

## Device evidence (24A435, before device handoff; no device testing by port agent after handoff)
- Default socket path (build with Terminus runtime bulk setup + lara socket carrier):
  `SEALED_TEMPLATE catalog verified (18 families ...)`, `bulk session begin`,
  `bulk session end reads=76 windows=76 ack_polls=50 observed_writes=1`,
  `SOCKET_CARRIER ACTIVE`, `libkrw selftest rc=0`, RemoteCall `remote getpid=1250`,
  NSBar apply/update/stop `1/1/1`, `SOCKET_CARRIER DEINIT PASS`, `runtime stopped clean`.
- Forced ANE-direct + `-terminusselftest` (with profile-plan-corrected
  `zero_h18_template` 2-map): `selftest direct read relay ... PASS`, exact/zero/max write
  PASS, bulk read/RMW PASS, stats `relay=13 zero=161 max=109 exact=3 composed=107
  bulk_reads=9 windows=9 ack_polls=5 observed=2`, `selftest PASS`, `libkrw selftest rc=0`.
- Caveat: repeated forced-ANE-direct stress on 24A435 exhausted ANE program resources
  (`code 54 no ANE resources`) until userspace reboot; final pacing uses Terminus defaults
  + slot-aware drain, but final default/forced-direct device re-test is pending device-agent
  handoff (device was locked/unavailable after reboot and only device-agent may test now).
  MTE/42-bit hardware validation also remains with device agent.
