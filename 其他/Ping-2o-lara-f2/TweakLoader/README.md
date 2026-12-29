# Tweak Loader

In **lara**, open **Tweaks → Tweak Loader**. The app builds these same
TweakCore and TweakUI sources as arm64e static libraries. See the
[lara host guide](../docs/TWEAK_LOADER.md) for SpringBoard effects, rollback and the
separate SnowBoard Lite copy and apply actions.

## Standalone demo

Open `LoaderDemo.xcodeproj` and run **LoaderDemo** on an iOS 17+ simulator.
The checked-in project uses only the local Swift package. Regenerate it with
`xcodegen generate` if targets or app files change. The app has its own bundle
identifier, sandbox and shared scheme. It only changes a SwiftUI Home Screen
inside the app. No integration with lara, device services or code injection is required.

### Try it

- Switch on Snow, IconShapes, IconBounce, Cylinder or Gravity. Tap a row for
  inline settings. Edits update the draft and live preview immediately without
  calling the host. When unapplied changes are present, use **Apply Changes**
  to save and commit to the host or **Revert** to discard draft edits. Use the
  **…** toolbar menu to **Apply saved** or **Reapply** the saved configuration.
  Tap icons, swipe pages, tap page dots or expand the preview. Reduce Motion
  suppresses animated effects.
- Ink is a bundled example. Use **+** to import `Examples/Midnight.json` or
  create a tweak. Swipe a field left in the creator to delete it. Imported
  and created tweaks start off. Expand a row to reset or export its configured
  values as defaults. Custom rows also support removal. Disable built-ins
  individually or use **… → Turn off all tweaks**.
- The **Host** button opens **Host Controls**. Disconnect or reject the next
  apply, then make an edit and tap **Apply**. A rejection preserves both the
  previous host configuration and your unapplied draft. Reconnect to apply or
  **Revert**. **Reapply** sends the current saved snapshot, including icons.
- **SnowBoard** accepts an unpacked `.theme` with `IconBundles/`, the
  `IconBundles` directory itself, or a flat directory of PNGs. Tap the theme
  name to search all bundle IDs. Restore Classic changes icons only. Reset
  options separately. A folder import replaces the current icon set.

## Data formats

Recipes follow lara v1 JSON with `@param:type|key|label|default` declarations.
See `Sources/TweakCore/Resources/Catalog.json` for the built-ins. Up to 9
unique controls, 32 KiB per recipe, 100 entries total. The loader accepts
only known declarative settings, never executable code. The `Setting` enum
defines the switch, color and slider ranges. Later enabled recipes override
earlier ones per key. Snow, bounce, cylinder and gravity add optional
preview-specific controls to the original format. Other loaders need support
for those keys to import those recipes.

SnowBoard 2.0 icon compatibility follows the repository's
[`TWEAK_LOADER.md`](../docs/TWEAK_LOADER.md). The loader accepts binary or
XML `IconOptions.plist` alone or in the selected folder. It reads
`CustomCornerRadiusEnabled`, `CustomCornerRadius` (0–30),
`CustomIconSizeEnabled`, `CustomIconSize` (0.3–1.5) and `HideLabels`.
Unknown keys are carried through. Enabled recipe values override these
base preferences in the preview and export. Use **Export SnowBoard files**
to save a binary plist, a flat IconBundles folder or a theme containing
both IconBundles and IconOptions.plist through Files.

Selection order per bundle ID is `-large.png`, `@3x.png`, `@2x.png`,
`@1x.png`, plain `.png`. The first valid square PNG wins. Limits are
2,048 IDs, 2,048 px and 2 MiB per image, 48 MiB combined. Exports preserve
the selected PNG bytes under canonical `-large.png` names. The loader
doesn't unpack archives or reproduce non-icon theme extensions, masks,
alternate resolutions or arbitrary theme metadata.

## Embed

Add this directory as a local package dependency and link **TweakUI** and
**TweakCore**. On the main actor, retain a `LoaderSession` initialized with
your own `TweakHost` and private directory. Present
`TweakLoaderView(session: session)` or supply a trailing SwiftUI closure
to add host-specific controls. Initialization and initial appearance only load
and preview the saved configuration without calling `host.apply` or
`host.reapply`. A host implements `name`, optional `isAvailable`, and
asynchronous `apply(_:)`. Call `session.edit` for draft-only updates,
`session.revert()` to discard draft edits back to `saved`, and await
`session.apply()` or `session.reapply()` to commit to the host (or
`session.update` for single-step saved host actions).
Use `reapply(_:)` to force a refresh of unchanged settings when needed.
The session rejects overlapping transactions. On failure the host must
compensate for partial effects and throw. An empty active-ID list removes all recipe effects. Settings,
effective icon preferences and theme images travel in the same snapshot.
The demo uses Application Support/TweakLoader/Library.plist and a separate
directory per imported theme. A failed manifest write triggers a host rollback.
The default rollback reapplies the previous snapshot. Hosts that share
editable preferences can implement `makeRollback(for:)` to capture their
exact values before the edit and return an async undo closure.

## Verify

Run from this directory. Change the simulator name if needed.

```sh
swift test
xcodebuild -project LoaderDemo.xcodeproj -scheme LoaderDemo -derivedDataPath build \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -parallel-testing-enabled NO test
xcodebuild -project LoaderDemo.xcodeproj -scheme LoaderDemo -derivedDataPath build \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -configuration Release build
```

The product is `build/Build/Products/Release-iphonesimulator/LoaderDemo.app`.
UI tests use an isolated temporary library per case. Core tests run on
macOS. TweakUI is iOS-only.

Recipe validation, compatibility logic, tests and Ink are adapted from
lara's declarative recipes. The app icon, Solarium wallpapers and Cyanide Classic
icons are from lara v1.0.31. See the [repository license](../LICENSE).
