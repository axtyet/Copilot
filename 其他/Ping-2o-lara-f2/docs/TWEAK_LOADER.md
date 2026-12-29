# Tweak Loader

Open **Tweak Loader** at the top of the **Tweaks** list, even while offline.
Expand a disabled tweak to see its effect in the Home preview. Collapse
the row to leave the preview, or switch it on and adjust controls to update the
live draft preview. Use **+** to create a recipe or import a JSON file, an icon
options plist or a theme folder. Tap a row to edit, reset or export its settings.
New recipes start disabled. Enabled recipes take effect in list order, with the
last value winning for each setting.

## What changes in lara

Opening the loader only previews the saved configuration and never touches the
device. All recipe toggles, sliders, imports, creations, resets, removals and
SnowBoard tab edits modify the draft and live preview only. When unapplied
changes exist, the bottom **Apply Changes / Revert** bar appears so you can
commit changes to the host or discard them back to the saved configuration.
Use the **…** menu (or **Host Controls**) to **Apply saved** before any edits
or **Reapply** to force-resync the saved configuration.

The **Host** button opens **Host Controls**. Open Lara’s first tab (wrench
icon) and initialize SpringBoard RemoteCall there before applying device
effects. A device change waits for the existing Lara helpers to finish on a
worker before the library is saved. A missing or replaced target rejects that
change and preserves your draft so you can retry or revert. Pure preview edits
work offline when no device operation is required. Use **Apply** or
**Reapply saved configuration** after reconnecting.

| Recipe setting | SpringBoard action | Limits |
| --- | --- | --- |
| `scale` | Home Layout Extras applies the Home scale with the existing padding and Dock scale | 0.5–1.5, rounded to whole percentages. On iOS 26 uses shared layout config (with page fallback); on iOS 27 uses `iconContentScale` + `adjustedIconContentScaleToFit`. |
| `columns` | SBCustomizer applies the grid with the current row and Dock counts | 3–6. No page arrangement or automatic Dock placement. A refresh may be needed. |
| `hideLabels` | SBCustomizer hides/shows Home labels (`_shouldShowLabel` swizzle on iOS < 18, `setShowsLabels:` + live icon view update on iOS 18+) | Restores swizzle, `showsLabels`, and visible icon views when turned off. |
| `flakes` with optional `speed`, `snowColor` | Snow replaces the named emitter on the Home window. | The flake count controls density. Speed changes motion, lifetime and emission together. The color tints the original sprite. |
| `bounce` with optional `lift` | IconBounce adds a continuous staggered bounce and wiggle to Home and available Dock icons. | False removes both animations. A lift of 17 gives 2.4 points of travel. The preview bounces on tap. |
| `rotation` with optional `reverse` | Cylinder curves Home icons around the vertical axis, excluding the Dock. | Static. 90 maps to a 0.24 radian curve. Reverse flips the turn. Only the preview animates page swipes. |
| `gravity` with optional `tilt` | Gravity Lite starts physics and updates direction. Disabling stops it. | Drop distance divided by 16 sets magnitude. Tilt is degrees from downward. The preview uses offsets and individual rotations. Tilt alone stays in the preview. |

The first three settings share preferences with Home Layout Extras and
SBCustomizer Extras. Out-of-range values stay in the preview and release
the corresponding preference on **Apply**. Disabling a recipe reveals the previous
enabled value. The last release restores the prior preference and reapplies
it, using Lara’s defaults for absent keys. Manual changes survive apply, reapply,
reopening and disabling. A changed recipe value can take control again.
Gravity uses the other Gravity Lite controls without editing them. Keep Lara
in the foreground and disable the recipe (then **Apply**) to stop physics.

**Copy and select in SnowBoard Lite** imports compatible PNGs as a separate
local theme. Check the imported and skipped counts. The importer can skip
files over 256 KiB. **Apply SnowBoard Lite selection** explicitly links the
current selection to this library and applies it. Restore an independently
enabled theme in SnowBoard Lite before linking. **Stop managing theme** stops
the linked theme and restores stock icons while the loader still owns it.
An external selection or enable change is preserved. Recipe toggles and
Restore Classic leave the separate selection and link alone. Importing
icons or a plist never implicitly links a theme.

The visual plugins act on the currently loaded Home views. Reapply after
SpringBoard recreates views or pages. IconBounce and Cylinder use independent
animation keys so removal preserves the underlying icon scale. A grid or
theme change refreshes active icon animations. Turning off the last recipe
for an effect removes it. Modifiers alone do not enable an effect. The loader
does not install the separate Cylinder visibility hook. Corners, icon tint,
grayscale, compact spacing, wallpaper and base icon options remain preview-only.

A successful device result means the existing helpers reported success.
There is no visual readback. Rollback uses prior Lara preferences and loader
ownership records, not a capture of SpringBoard’s view hierarchy. A failed
device call may have partially changed the screen. The host attempts to
undo attempted changes on the same target, reports incomplete rollback
and preserves newer manual edits. Check Lara’s log if recovery fails.

SpringBoard RemoteCall actions are serialized on one worker with a
lifecycle drain gate. A timeout, unexpected return fault, reply failure or
broken session marks that session unusable and quarantines its worker so a
second session cannot attach to the same SpringBoard process. Tweak Loader
shows **SpringBoard session faulted** in Host Controls. Open Lara’s first tab
(wrench icon), tap **Respring**, then initialize RemoteCall before applying
again.

On iOS 27 SnowBoard Lite uses only a masked `UIImageView` overlay on visible
application icons (no `SBIcon` subclassing, IconServices seeding,
`overrideImage` or shared icon-cache writes). It collects list views from
SpringBoard’s windows and falls back to the root folder’s `iconListViews`.
Widgets and folders are never overlaid. Stop removes the overlays and retained
images; a partial failure keeps cleanup state for retry. Overlay teardown,
stale cache releases and final UIKit image deallocation run on SpringBoard’s
main thread. Home icon scale keeps
a versioned baseline per location, device and build, recovers contaminated
legacy values from the untouched Folder config or stock icon cache, and skips
page rebuilds when the requested layout is already unchanged.

Lara’s `lara.log` is appended across launches (rotated only above 4 MB) so a
fault from the previous session survives a respring or relaunch. High-volume
`libkrw` kread/model-load lines and other noise are filtered from display and
memory is capped at 4,000 lines / 1,000,000 characters (including merged log
blocks). Log writes no longer fsync on every line, so heavy SpringBoard logging
cannot stall the main thread; the file is synced when Lara backgrounds. The
Home preview caches decoded theme icon images so dragging and slider edits do
not re-decode every PNG on each frame.

## Files and formats

Recipes are declarative v1 JSON. Each of the 1–9 unique controls uses
`@param:type|key|label|default`. See the [built-ins](../TweakLoader/Sources/TweakCore/Resources/Catalog.json),
[Ink](../TweakLoader/Sources/TweakCore/Resources/Ink.json) and the
[Midnight example](../TweakLoader/Examples/Midnight.json). The loader limits
each recipe to 32 KiB and the library to 100 entries. It never runs scripts.

| Type | Keys and ranges |
| --- | --- |
| `switch` | `dark`, `compact`, `hideLabels`, `grayscale`, `bounce`, `reverse` |
| `color` | `accent`, `snowColor` in `#RRGGBB` format |
| `slider` | `radius` 0–30, `scale` 0.3–1.5, `columns` 2–6 (integer) |
| `slider` | `flakes` 10–200, `speed` 0.25–3, `lift` 5–24, `rotation` 30–180, `gravity` 4–24, `tilt` −15–15 |

The **SnowBoard** tab reads and exports SnowBoard 2.0 icon options and
PNG themes. Enabled recipes override matching base options in the preview
and export. See the [package guide](../TweakLoader/README.md#data-formats)
for supported plist keys, PNG selection order and limits.

`Application Support/TweakLoader/Library.plist` stores the library, base
options, preview theme ID and optional linked device theme ID. Each imported theme has its own UUID directory
next to the manifest. The loader starts a new library and does not migrate
older saved files. A failed manifest write triggers the same device and preference rollback.

## Targets and verification

The lara project builds **TweakCore** and **TweakUI** as native static
libraries from the synchronized directories in `TweakLoader/Sources`.
They inherit the project's arm64e architecture and target iOS 16 like lara.
The app copies the five resources into its main bundle. SwiftPM uses the
same sources with `Bundle.module` for package clients and the standalone
demo. The demo's mock controls are separate from the lara host.

The lara target links and embeds SnowTweak, IconBounceTweak and CylinderTweak
in Frameworks. Their typed interface in `tweaks/TweakABI.h` describes the
visual parameters. `lara/classes/TweakLoader.m` handles Home rendering through
the existing worker. Recipes cannot load libraries from user storage. The
demo and Swift package do not link these device plugins.

Run from the repository root on a Mac with Xcode.

```sh
swift test --package-path TweakLoader
sh TweakLoader/Tests/LaraHost/run.sh
xcodebuild -project lara.xcodeproj -scheme lara -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

The host checks use temporary files and an isolated defaults suite. They
record requested operations at the device boundary and cover readiness,
preference ownership, range handling, reopening, partial failure, target
replacement, theme linking, plugin settings, removal and rollback. The same
script runs native checks for sprite decoding, timing, curve direction and
layer scale preservation. It also tests foreground scheduling with a blocked
worker, duplicate events and invalidated completions. These checks do not exercise SpringBoard or the
iOS-only SnowBoard Lite importer.

The control syntax follows Cyanide's `@param` convention. Icon compatibility
follows SparkDev's SnowBoard 2.0.6 format.
