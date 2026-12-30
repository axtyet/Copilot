# Maintaining the iOS Fork

This fork adds an iOS client to the upstream FlClash, which has none. Read this before merging upstream, and before
changing the iOS tab bar. The design itself is in `architecture.md`, under iOS Packet Tunnel and iOS Tab Bar; building
and signing are in `commands.md`, under `make package-ios`.

The rule that keeps merges cheap: iOS code goes in files of its own, and a shared file gets only the few lines that
reach it. Do not refactor, reformat or fix upstream code here along the way.

## Where the Fork Differs

Files only the fork has, which upstream cannot conflict with:

- `ios/`: the app, the packet tunnel extension, the Control Center toggle, the Xcode project, and in `ios/Core/` the
  library the first two link; see One Core, Two Processes, MITM and Scripts, The Control Center Toggle, and Shortcuts.
- `lib/core/ios/`: the Core backend that moves between the app and the extension.
- `lib/providers/ios_tunnel.dart` and `lib/manager/ios_tunnel_manager.dart`: what the tunnel starts with, and the
  restart offered when that changes; edits applied as the app is left; see Settings on iOS.
- `lib/views/config/ios_always_on.dart`: the switch of Always On; see there.
- `lib/widgets/app_navigation_dock.dart` and `lib/providers/tab_bar.dart`: the tab bar.
- `.github/README.md` and its English copy `.github/README_en.md`, which present the fork as SwiftFlClash. GitHub shows
  the first one instead of the root one. Leave the root READMEs to upstream.
- `.github/workflows/ios.yaml` and `.github/ios_signing.md`: the unsigned IPA for others to sign.
- `tool/build_ios_core.sh`, `tool/ios_core_manifest.py`, `tool/package_ios.sh`, and the tests in `test/core/ios/`,
  `test/manager/ios_tunnel_manager_test.dart`,
  `test/providers/tab_bar_test.dart`, `test/widgets/app_navigation_dock_test.dart`, `test/views/about_ios_test.dart` and
  `test/l10n/ios_localizations_test.dart`, `test/views/ios_always_on_test.dart`,
  `test/providers/ios_auto_run_test.dart`.
- `lib/common/ios_localizations.dart`: the app's name in its text, and how to install the MITM certificate.
- `lib/common/ios_certificate.dart`: the MITM certificate's trust and install.
- `ios/Host/AppIcon.icon` and `assets/images/icon_ios.svg`: the logo.
- `ios/Core/ConcordTsnet-Info.plist`, for the frameworks of the Core and Tailscale, and `ios/Core/tsnet_runtime.go`; see
  Tailscale.

`concord/` and `plugins/prism_ui` are upstream's submodules, unmodified. Never commit inside them for iOS.

Shared files the fork edits, those upstream changes most often first. After a conflict, or when upstream moved the code
elsewhere, the right column must still hold:

| File | What must survive |
|---|---|
| `lib/providers/actions/setup.dart` | `setListening` starts and stops the tunnel through `iosCore`, with `iosTunnelOptionsProvider`; `restoreService` asks it for a run in progress, and ignores auto run; `_follow` adopts the Core that took over; no apply is split between the two Cores |
| `lib/enum/enum.dart` | `SupportPlatform` has `IOS`, and the current platform resolves to it |
| `lib/models/config.dart` | the default dashboard is the phone's on `isMobile` |
| `lib/core/controller.dart` | the backend falls to `iosBackend` before the desktop one; on iOS the preload waits for the apply, and `initGeo` unpacks the rule data |
| `pubspec.yaml` | `assets/data/` leaves iOS out; see The App's Size |
| `lib/views/config/general.dart`, `lib/views/usage/usage.dart`, `lib/providers/usage.dart`, `lib/common/recipe.dart` | the settings hidden on iOS; see Settings on iOS |
| `lib/views/config/network.dart` | the MTU row shows what the tunnel uses |
| `lib/application.dart` | iOS gets `IosTunnelManager` for `VpnManager` |
| `lib/views/dashboard/widgets/memory_info.dart` | the Core's memory comes from the tunnel |
| `lib/views/config/tailscale.dart`, `lib/views/config/mitm_module_detail.dart` | iOS counts as running TUN, and as `ios` to a module |
| `lib/providers/actions/core.dart` | `_adoptSession` |
| `lib/providers/mitm.dart` | `MitmModuleContent` waits while the Core connects, for one not yet initialized answers `not initialized`; ours until upstream orders the two |
| `lib/providers/actions/system.dart` | `openAppSettings` opens the app's page in the system's Settings |
| `lib/common/path.dart` | the home directory is the App Group's, the databases stay outside it |
| `lib/common/system.dart`, `lib/common/link.dart` | `isIOS`, `isMobile`, how the app exits; no link stream |
| `lib/manager/connectivity_manager.dart` | network changes come from `iosTunnel` |
| `lib/common/function.dart` | `Debouncer.flushAll`, see Leaving the App |
| `lib/core/api/channels/ffi_channel.dart` | the Core the app links opens with `NativeConcordLibrary.linked` |
| `lib/core/desktop/ipc_auth.dart` | `IpcDialHandshake`, the dialling side |
| `plugins/native/rust/`, `plugins/setup/setup_hooks/lib/src/target.dart` | what is compiled out for Android is out for iOS too; the iOS targets |
| `lib/views/about.dart`, `lib/views/tools.dart` | on iOS the title is the bundle's name, SwiftFlClash, the logo is `icon_ios.svg`, the project and Telegram links are the fork's with upstream's project below, the designers of upstream's icon are left out, and nothing offers an update |
| `lib/common/mitm_trust.dart`, `lib/views/config/mitm_certificate.dart` | iOS gets `IosMitmTrustStore`, its own tip, and no remove button |
| `lib/common/app_localizations.dart` | text comes from `localizationsOf`, see The App's Name; a saved language is not read on iOS |
| `lib/bootstrap.dart` | no update check on iOS: it would announce upstream's releases, which have no iOS build |
| `.github/ISSUE_TEMPLATE/` | the forms ask about iOS only and link to the fork's Telegram group; keep ours, under upstream's file names, which `issue-gate.test.js` reads |
| `lib/pages/home.dart`, `lib/manager/app_manager.dart`, `lib/manager/theme_manager.dart`, `lib/providers/actions/theme.dart`, `lib/providers/state/navigation.dart`, `lib/views/theme.dart` | the tab bar, below |

List the current set with `git diff --stat --diff-filter=M origin/main HEAD`.

## Merging Upstream

`origin` is upstream, read only for us; the fork is the other remote. It has two long-lived branches:

- `main` mirrors upstream. Never commit to it or merge the iOS work into it; it only fast-forwards, with
  `git push <fork> origin/main:main` or Sync fork on GitHub.
- `ios` holds the iOS work and is the default branch, so its README, its manual workflow runs and any schedule are the
  ones GitHub uses. Upstream is merged into it, not rebased under it, since it is published.

Commit and push only when the user asks. A push to `ios` that changes more than Markdown starts a build
and cancels the one still running.

1. Start on `ios` with a clean tree, then `git fetch origin` and read `git log --oneline HEAD..origin/main`. If
   upstream has added an `ios/` of its own, stop and ask the user: the two then need a decision, not a merge.
2. `git merge --no-commit origin/main`, and resolve by the table above. For a generated file or a lock file take
   upstream's side: the fork's `plugins/native/rust/Cargo.lock` holds an older `libc` for no recorded reason. Then
   `git submodule update --init --recursive`.
3. Check the pins against the local toolchain: `concord/rust-toolchain.toml`, and Flutter in `project.md`. A checkout
   may carry a private toolchain in a git-ignored directory; use that one, and install nothing globally unless told to.
4. If the `concord` pointer moved, compare `ios/Shared/Concord.h` with `bins/ios/src/abi.rs` and `crates/ffi/src` inside
   it. The header is written by hand, so a changed signature or struct still links, and then corrupts memory. Compare
   `ios/Core/lib.rs` with `bins/ios/src/lib.rs` and `core.rs` as well, and `script_worker.js` with
   `crates/mitm/src/quickjs`; see MITM and Scripts. Go through the table in Changes to the Core: a change upstream has
   made itself is dropped here.
5. `flutter pub get`, then the code generation in `commands.md`. Drop a generated file whose only change is a hash of
   code the merge did not touch.
6. Look for what upstream added without iOS in mind. None of it conflicts:
   - `git diff HEAD -- lib | grep -nE '^\+.*(isAndroid|isDesktop|isMacOS|Platform\.|coreLib)'` before the merge is
     committed. Each new branch needs an answer for iOS, often `isMobile`.
   - a new plugin or a new method channel with no iOS side throws `MissingPluginException` when it is called.
   - a setting that needs a desktop or Android service should be hidden on iOS.
   - a new text that says FlClash fails `test/l10n/ios_localizations_test.dart`; see The App's Name.
7. Run `flutter analyze --no-fatal-infos`, the format check, and the full `dart run tool/test.dart`. No host test runs
   as iOS, since `system.isIOS` is false there, so a green suite does not cover the lines in the table.
8. Rebuild the Core first, then the app: `tool/build_ios_core.sh iphoneos`, `flutter build ios --release`. The app build
   links whatever library `build/concord/` holds and does not notice an old one.
9. On a phone, check: import a profile, start and stop, traffic and delay tests through a proxy and direct, a switch
   between Wi-Fi and cellular, waking from the lock screen, quitting the app with the VPN on and opening it again, and
   the tab bar. Installing over the app stops a running VPN.

## The Tab Bar

From iOS 26 on the app shows the system's own bar, so that the system decides where it stands. `AppNavigationDock`
replaces upstream's `NavigationDock` at the one place `home.dart` builds it. Other platforms still get upstream's, and
so does an older iOS: its bar has no Liquid Glass and does not fit the app's look. `AppNavigationDock.isNative` tells.

Measured on iOS 27.2 in the iPhone Duo simulator:

| Posture | Window | Safe area | Where the system puts the bar |
|---|---|---|---|
| closed, upright | 466 × 678 | right 84 | right side, icons only |
| closed, on its side | 678 × 466 | 84 on the camera's side | the camera's side, clear of the camera |
| open, on its side | 951 × 669 | right 84 | right side, icons only |
| open, upright | 669 × 951 | top 82, none at the sides | the foot, icons and labels |

Any other iPhone held upright has it at the foot. On its side, and on an iPad, the app keeps upstream's sidebar.

### What Must Hold

- **Host a whole `UITabBarController`, laid out for the window.** Only the controller's bar moves on iPhone Duo; a bare
  `UITabBar` always stays at the foot. `NativeTabBar.swift` embeds the controller in a narrow platform view that shows
  only its bar, and sets its frame from the strip's own edges.
- **Keep `gestureBlockingPolicy: doNotBlockGesture` on the `UiKitView`.** With an eager gesture recognizer and the
  default policy the bar was drawn but no tap arrived: Flutter cancels the bar's own recognizers. Dialogs still cover
  the bar, because Flutter hit-tests what is above it first.
- **Leave the controller's hit testing alone.** The touch lands on views UIKit does not keep under the tab bar, so a
  filter on `tabBar` descendants drops every tap.
- **Set the tint on the controller's view.** On the tab bar itself it has no effect.
- **Placement comes from the safe area, synchronously.** `stripOf` takes padding on one side only as the bar's place;
  the other iPhones pad both sides alike on their side. `replacesSidebar` adds the open, upright Duo, told from an iPad
  by the display's shortest side. Widgets call these directly, so nothing flashes on unfolding; `TabBarOnly` carries the
  answer to the providers one frame later, as the view size does.
- **On an open Duo the pages keep the wide layout** and only the navigation is the phone's. So `isMobileView` stays
  false there, and code that asks "is there a tab bar" must also read `tabBarOnlyProvider`, as
  `currentNavigationItemsState` and `moreToolsSelectorState` do. Otherwise a page is in neither the bar nor Tools.
- **At most five destinations.** Upstream's mobile set reaches five while capturing. Past five, UIKit is known to fold
  the rest into a More list, which the bridge does not handle. If upstream adds a sixth, decide what moves to Tools.

A new destination needs nothing on the native side: its label and `Glyph` are sent over, the icon rendered to an image.

### When Upstream Changes Navigation

- `home.dart` or the sidebar reworked: re-apply three things. The dock is built through `AppNavigationDock`; the bottom
  inset and `_BodyPadding` apply only when the bar is at the foot; the sidebar is off when `replacesSidebar` says so.
- `NavigationDock.insetOf`, `NavigationDockDestination`, `GlyphPainter` or `Glyph` changed in `prism_ui`: these are all
  the bar uses from it, in `app_navigation_dock.dart`.
- The floating navigation bar setting: it has no effect on iOS and is hidden there. Do not bring it back on a merge.

### Checking It

- The tests above pin what crosses the channel, the placement and the destinations. The Swift side has no tests.
- Look at it in an iPhone Duo simulator in all four postures, then switch tabs, open a dialog and a sheet over the bar,
  push a page, and change posture with a page pushed. Closed, a pushed page hides the bar; open, it stays.
- Look at iOS 18 too: upstream's floating bar, clear of the last row. Boot one simulator at a time.
- The simulator needs the Core built with `tool/build_ios_core.sh iphonesimulator`. `simctl io screenshot` fails on
  iPhone Duo; take the picture from the Simulator app or a tool of your own.
- To see the shell without a profile or the first-run disclaimer, build a throwaway entry point with
  `flutter build ios --simulator -t`, showing `HomePage` with the overrides `test/widgets/navigation_dock_test.dart` uses.
  Keep it out of the repository. The disclaimer in the real app is the user's to accept, not an agent's.

## Settings on iOS

The tunnel reads its options once, as it starts: MTU, congestion control and routes. `encodeTunnelOptions` makes them
from Android's `vpnOptionsProvider`, so MITM modules' routes and the private-route bypass are already in. The app saves
them in the VPN configuration, where a start from the system's Settings finds them too, and the running tunnel hands
back what it started with. An MTU left at upstream's 9000 becomes 4064, above which an extension's TUN is known to slow
down; any other value is used as set. `extensionMtu` does it for the tunnel and for the row in Settings. The saved value
stays 9000, as in older installs and backups of other platforms, so a 9000 typed there counts as the default too.

The tunnel stays the default route of each family it takes any of, and names what it leaves out as excluded routes.
`0.0.0.0/8`, `fe80::/10` and `ff00::/8` are never named: the system keeps them off a VPN by itself.

Hidden, most because nothing on iOS can carry them out:

| Setting | Why |
|---|---|
| Always find process, the per-app traffic ranking | the system names no app for a connection. Process and UID rules stay, for profiles shared with other platforms |
| The redir port | nothing can redirect a connection to it |
| On-demand, minimize on exit | made for Android and the desktop. |
| Auto run | it acts only as the app opens anew, and would undo a stop. `restoreService` ignores it, since a backup may carry it; Always On stands in its place |
| Language | the app's page in the system's Settings has it |
| Text scale | the system's text size counts, with the one it keeps for a single app |
| Font, filled list icons, liquid glass | a choice of the fork's: the defaults look most like iOS |
| The theme color that follows the system | iOS has no accent color to follow. One saved before counts as the default color |
| The `PRE` corner banner | the fork builds as `pre` for good, so it would mark every release. `DEBUG` and `DEVELOPER` still show |

A text scale, font, icon style or glass saved before or brought by a backup is kept but not drawn: `asOnIos` in
`lib/models/ios_theme.dart` puts the defaults in their place.

The theme mode goes to the system too: `WindowStyle.swift` sets it on the window, or the file and photo pickers would
stay light over a dark app. The theme page draws the bottom bar floating, and of glass where it is the system's own.
Its preview stands alone there, as what upstream lists beside it is fixed on iOS or set right below.

### Leaving the App

Upstream holds an edit back before it reaches the Core: 2 to 10 seconds for one that applies the profile again, 0.6 for
the rest. iOS suspends the app about a second after the user leaves it, so the edit would wait until the app is opened
again. `IosTunnelManager` runs what waits in `debouncer` as the app is left, and `BackgroundTime.swift` asks the system
for 20 seconds to finish it. The delays stay upstream's while the app is open.

### Script Notifications

What a script says with `$notification.post` comes as a system notification, also with the app closed.

- The packet tunnel watches `events.watch` in its own session and posts each `scriptNotification` itself, in
  `ScriptNotice.swift`: the app does not run in the background to do it. The same words again replace the notification
  that said them.
- An extension posts with the app's permission and cannot ask for it. So `IosTunnelManager` has the app ask, once a
  tunnel runs with MITM on and a module that has scripts. The system asks the user only the first time.
- While the app is open its own banner, upstream's, shows the text. `ScriptNoticeCenter.swift` keeps the system's
  banner back then and leaves the notification in the list.
- A tap opens the address the script gave, `http` and `https` only, as upstream's banner does.
- The simulator has no VPN. On a phone, run a module whose timed script posts every minute, and lock the screen.

### Always On

A switch of the fork's own, in place of auto run and on-demand. The system then starts the tunnel again when it ends by itself: killed at
the memory limit, after a restart of the phone, after an update of the app.

- `OnDemand.swift` keeps the wish in the app's own defaults and saves it as a rule that always connects. The rule stays
  with the VPN configuration, where the Control Center toggle finds it.
- `isOnDemandEnabled` is on only while the VPN is. A stop in the app or in Control Center turns it off first, or the
  system would undo the stop; a start turns it on once the tunnel is up, or the system would retry one that cannot start.
- The app follows a tunnel that ended by itself with a stop of its own run. `stopTunnel` in `backend.dart` keeps that one
  from the system, and reports the tunnel again when it was back before the app had left it.
  iOS reports one end several times, once per manager loaded; a second stop would pass for the user's.
- The simulator has no VPN. On a phone, kill the tunnel's process and see it return.

`CFBundleLocalizations` in `ios/Runner/Info.plist` puts the language there, and `UIPrefersShowingLanguageSettings` shows it
to users with one language too. The system restarts the app in the language picked. When upstream adds a language, add it
to the list: `test/l10n/ios_localizations_test.dart` compares the two.

What the system shows as it asks for the camera or the photos is in `ios/Host/InfoPlist.xcstrings`, in the same
languages; the test compares these as well. `Info.plist` keeps the English text for any other language.

## One Core, Two Processes

The app and the tunnel each run a Core of their own, from one file: `ConcordCore.framework` in the app, which both link.
Linked into each of them it took its 29 MB twice.

- `tool/build_ios_core.sh` links it from the archive Cargo builds, and exports `concord_*` and `flc_*` alone. A new
  function the app calls needs one of these prefixes and a line in `ios/Shared/Concord.h`.
- Runner embeds and signs it. The tunnel finds it through its `LD_RUNPATH_SEARCH_PATHS`, as an extension may not carry
  frameworks of its own.
- A port one of them holds is not free for the other. The Core opens `dns.listen` with the profile, not with the run, so
  the tunnel ends with the fallback profile in a home of its own: iOS may keep its process, and the next tunnel runs in
  another. The app holds that port while the VPN is off and gives it up only once a tunnel runs, so a session with a
  listener that failed names no digest, and the app applies the profile again.
- This framework and Tailscale's are stripped. The build phase Core Symbols puts their dSYMs into an archive, so crash
  reports of a release still name their functions.
- Each process still has its own data, and code read from a file does not count toward the tunnel's 50 MiB. Measured in
  the tunnel of an iPhone 18 Pro with one profile, a copy each against one for both: 9.9 to 10.9 MB against 10.2 to 10.4
  once settled, up in 0.9 to 1.0 s, but for one start of 31, against 0.8 to 1.0. In the simulator, five runs each of
  six clients through MITM, a script and bodies of up to 2 MB peaked at 26 to 34 MB both ways.

## MITM and Scripts

Upstream's iOS library has neither: `HostProfile::ios()` sets `mitm: false`, and `bins/ios` leaves out the engine's
`script` feature. `concord/.agents/reference-choices.md` has the reason: the 44 MiB the Core works to there has no room
for them yet. The fork turns both on without touching `concord/`:

- `ios/Core/lib.rs` compiles upstream's own `bins/ios/src` files by path and wraps `Core::new` to set `host.mitm`. A
  file, or a method of `Core` that `abi.rs` calls, which upstream adds there fails the build until the wrapper has it.
- `tool/ios_core_manifest.py` writes the crate's manifest into `build/concord/app/` from `concord/Cargo.toml` and
  `bins/ios/Cargo.toml`, with upstream's lock file, so versions, patches and profiles follow the submodule. It adds
  `script`, and generated bindings for `rquickjs`, which ships none for iOS. The crates come from
  `build/concord/app/concord/`, links to the submodule's files but for those the patches change; see Changes to the
  Core.
- MITM runs with the Core's default limits, by the user's decision: the fork reproduces upstream and adds no limits of
  its own. The system kills the packet tunnel at 50 MiB, and with these defaults a few 5 MB responses took the Core past
  140 MiB on a Mac. If the VPN keeps dropping in daily use, `06e1b2c1` has a smaller set in `lib/common/recipe.dart`.
  Scripts no longer take part in that; see below.
- The certificate goes through Safari, which `CertificateInstaller.swift` serves it to on the loopback. A Dart server
  stopped answering in the simulator once Safari was in front. The user installs the profile and turns on trust in
  Settings; no API does either. `certificateTrust` checks a leaf the Core signed: with the profile installed it passes
  the basic policy, and the SSL one only once trust is on too.
- `CONCORD_PRODUCT_NAME` in `tool/build_ios_core.sh` names the certificate. One made before it was set says Concord.

If upstream turns either on for iOS itself, drop the wrapper and build `-p concord-ios` again.

### Changes to the Core

`ios/Core/patches/` holds every change, a patch file per topic. `tool/ios_core_manifest.py` applies them in the order
of their names to copies of the files they name. The build stops at a patch that no longer applies. A stop is not proof
that upstream did the same: read its new code, then bring the patch up to date, or drop it by the table.

| Patch | What it is for | Drop it when |
|---|---|---|
| `01-scripts-in-web-view` | Scripts in a Web View, below | upstream runs scripts outside the tunnel's process |
| `03-stash-inline-scripts` | Stash told from Surge | upstream reads the module of the check below as `stash` |
| `04-protocol-rules` | `PROTOCOL,TLS` and `PROTOCOL,HTTP` | upstream reads both by the check below |
| `05-script-requests` | `$httpClient` and `$task.fetch` | see Modules of Four Apps |
| `06-script-environment` | what a script finds: `$environment`, `$loon`, `$task`, timers, bytes | the same |
| `07-jq`, `jaq-json/like-jq` | jq edits that act as jq 1.8 does | the same |
| `08-bodies` | bodies whose coding is mislabelled, cut short or doubled | the same |
| `09-connections` | plain HTTP on listed ports, answers for a host no server has, lenient replies | the same |
| `10-fields-and-patterns` | quotes and regular expressions as the four apps read them | the same |
| `11-loon-lines` to `14-surge-lines` | the lines of one format each; `14` has the rules all share | the same |
| `15-refused-entries` | a module's DNS or host entry the profile refuses, or a `GEOSITE` category the data lacks, goes alone | the same |
| `16-inline-script-check` | `mitm.readModule` finds the scripts a module carries inline | its `issues` stay empty for such a module |
| `17-pattern-memory` | a module's patterns without the cache each used one kept, below | upstream's `Pattern` keeps no lazy DFA |
| `18-idle-reports` | an idle direct connection without a timer, see Battery | upstream's `relay` keeps no timer for an attached stack that moves nothing |

To change one: make a repository of `build/concord/app/concord/crates` outside this one, commit it, edit, then write the
difference over the patch. `05` to `16` build on each other, so the ones after it may need new context. Unit tests
stay out of the patches: upstream's own fail where a patch changes what they pin.

To drop one, delete its file, its row and its text here, then build and check again.

**Stash told from Surge.** Upstream takes any text with a line from `[` to `]` for a Surge module. A Stash override that
carries its script inline may have such a line of JavaScript, and then nothing of it was read. The change asks for one
that is not indented as well, as a section is and a script in YAML never is. To check: give `mitm.readModule` an
override whose `script-providers` payload has the line `["a", "b"]`; its `format` must be `stash`.

**`PROTOCOL,TLS` and `PROTOCOL,HTTP`.** A Stash module may close the TLS on a host's port 443 that MITM does not
decrypt, or what is neither, so that an app falls back from a protocol of its own to HTTPS, which the module can read.
Upstream ignores such a rule.

- `mitm/module/rule.rs` turns them into `NETWORK,TLS` and `NETWORK,HTTP`, two values the fork adds to `NETWORK`.
- MITM tells what a connection speaks from its first byte and hands that on in `Offer::Declined`. A TLS record that
  holds no ClientHello, as an app's own protocol may send, counts as TLS. A client that sends nothing for 5 s counts as
  neither.
- A request MITM decrypted counts as HTTP. Stash's documentation does not say so, but a module that closes a host's TLS
  still has scripts for that host. Counted as TLS, every request of the host was refused, and only while another
  module had a rule on URLs, since the request is looked at for those alone; otherwise it is undecided.
- A connection MITM did not look at, or a UDP one, is undecided: neither the rule nor its `NOT` matches. So the rule
  does nothing while MITM is off, or for a port or host MITM leaves alone.
- The rule still goes by the name of the address, since such a connection carries none.
- To check: give the module `mitm.readModule` reads the line `AND,((DOMAIN,a.test),(PROTOCOL,TLS)),REJECT`. Upstream
  lists it under `ignored`, with the reason `ruleType`, until it reads it. Then add a `URL-REGEX` rule and send that
  host, on 443, a TLS record with no ClientHello, and HTTPS: the first is closed and the last is served. With
  `NOT,((OR,((PROTOCOL,TLS),(PROTOCOL,HTTP))))` in place of `PROTOCOL,TLS`, bytes that are no TLS are closed.

**A module's patterns.** Each pattern that was tried once keeps its regular expression for as long as the profile runs,
some 85 KB, and most of that is the cache of a lazy DFA. The change builds them without one, 24 KB each, but for those
of bodies, where it pays off. Both gave the same answer for 360,000 pairs of pattern and address, in 0.28 µs instead of
0.17 on average. To check: with a module of over 1,000 patterns, open 400 addresses its rules name and read the
footprint. In the simulator that was 25 MiB before and 20 after.

### Modules of Four Apps

Patches `05` to `15` come from reading some 2,400 published modules for Surge, Loon, Quantumult X and Stash, and running
a part of them, in the Core against a stand-in internet. Each fixes a line or a script that the app a module was written
for accepts and upstream ignored or ran otherwise.

- To see whether upstream still needs one, give `mitm.readModule` of upstream's own Core, on a desktop, a module with
  the lines its patch names, and read `ignored` and `issues`. What a rule does shows only in a request.
- A bad entry costs that entry, never the module or the profile: this is what `13` and `15` are for.
- For a category, `15` hands the load the names in `GeoSite.dat`. Upstream finds a missing one only as it compiles the
  rules, refuses the whole profile and then every connection. A profile's own rule is still refused so, and so is a
  module's when the apply itself has to download the file. To check: a module with `GEOSITE,no-such-code,REJECT`
  applies, and `mitm.moduleStatus` lists the line under `refusedRules`.
- An inline script stays in memory and is never a file. Upstream's check looks for the file all the same, so the module
  page marked each such script `no such file or directory` while it ran; `16` is for this.
- An app's own quirk stays with its format. An empty body goes past a Quantumult X script only, and a bare
  `hostname` covers the ports its rules name only there.
- jq follows jq 1.8: an edit through `null` makes the path, and `del` of several paths takes them from the end.
- `script_worker.js` tries a script that does not compile once more as the body of a function, for a `return`, or an
  `await`, at its top level. Requests past 20 at once wait instead of failing.

Left as upstream has it: `$httpAPI` and `$network` beyond their shape, `?` in `[Host]`,
`event-name=notification`, and QUIC, which no module can decrypt here.

Also left: in `redir-host` mode a connection goes by the name last resolved to its address, so a listed host that shares
one with another may pass undecrypted, and a module works by turns. The profile's `fake-ip` mode or its sniffer, with
`force-dns-mapping`, is the answer, not a patch.

### Scripts in a Web View

A script takes many times the body it reads, and QuickJS takes it from the tunnel's 50 MiB. On iOS every kind of module
script runs in a `WKWebView` the tunnel opens with the first one, whose process has a limit of its own. Profile scripts
stay in QuickJS: they run in the app.

- `ios/Shared/ScriptHost.swift` owns the web views and answers their `swiftflclash://` requests from the Core.
  `ios/Core/script_page.html` starts a worker for each run and ends it when the run does, which stops an endless loop.
  `script_worker.js` stands in for the native half of `prelude.js` and `quantumult.js`, which run as QuickJS has them,
  and takes the rest of the web away: a script reaches the network through `$httpClient` and the Core's rules alone.
- `ios/Core/web_script.rs` is the Core's end. `01-scripts-in-web-view.patch` makes it a child module of a copy of
  `quickjs/run.rs`.
- `CompressionStream` and `DecompressionStream` stay, though upstream's engine has neither: scripts for Stash, whose
  engine is WebKit, unpack bodies with them. They reach no network. A script that falls back to QuickJS goes without.
- A script whose text has `DOMParser` runs in a frame of a second web view, as a worker has no document; see Scripts
  That Parse Pages.
- A timer goes through a message first: WebKit makes a hidden page's timer that some ten others led to wait a second.
- The call that starts a run has its answer when the run ends. Without a call to answer WebKit suspends the page, and a
  script that only waits then sleeps on: in the simulator a timer of 3 s had not fired after 12.
- When upstream changes `quickjs/`, compare the natives `install` sets in `run.rs`, its limits and its messages with
  `script_worker.js`.
- A script upstream's engine refuses at load is still refused: it compiles each one, then keeps the source. A script
  that finds no web view within 3 s, or loses it before it starts, runs in QuickJS; one that loses it later fails.
- `script-memory` and the memory share of a slot no longer bound a script. Its timeout does, and the system ends the
  web process when it grows too large; the next script opens another.
- Bodies cross in pieces of 512 KiB, each asked for once the last has arrived. Whole ones left copies on their way in
  the tunnel: with six clients loading bodies of up to 6 MB in the simulator, QuickJS peaked at 99 MiB, whole bodies at
  75 to 84 and pieces at 60 to 64. The bodies were what was left; see Large Memory in Files.
- The web view itself takes about 3 MiB of the tunnel, measured on a phone.
- Upstream's own script tests can run against it on a Mac: build the copied crate's tests with `ScriptHost.swift`
  linked in and the run loop on the main thread. All pass but those of QuickJS's memory limit and thread.

### Scripts That Parse Pages

Some scripts parse the page they change with `DOMParser`, which upstream's engine lacks. Here they get WebKit's own.

- `document` in `web_script.rs` finds them by the name in their text, and `flc_script_host` hands `ScriptHost` a number
  for each. The Core has the second view opened as it compiles the first one, not at the first request.
- `script_frame.html` is the frame, sandboxed without its origin: a script reaches neither the page around it nor other
  frames, and a run's name cannot be guessed. The page's policy keeps it off the network. `script_worker.js` hides the
  frame's own `document`, `window` and `location`, so a script finds the names it finds in a worker, and what it needs
  to edit a parsed document.
- All frames share one thread, and nothing ends an endless loop there but the loss of the view. The page beats while it
  has frames; when it is to end a run and does not beat for 2 s, `ScriptHost` opens another view, moves the scripts
  that had not started to it, and from then on runs the last script that asked for something in a worker.
- `ScriptHost` calls the page only when it has no frames or has just beaten. WebKit keeps the process of a view that is
  gone at full speed while a call to it has no answer; without one it lets the system suspend it. The simulator does
  not suspend it: there the loop goes on at the lowest priority.
- Measured in the simulator: about 6 ms more than a worker for a page of 180 KB, a median of 0.2 s with six pages of
  1 MB at once, and the tunnel's memory as with workers. On an iPhone 18 Pro a published script changed its page in 60 ms.
- Without a web view these scripts fail, and the page stays as it was.
- To check: a script that removes an element of a page through `DOMParser`; one with `while (true) {}` beside others;
  and one that takes the global object from `Function('return this')()` and loads an image, a frame and a `fetch` from a
  server on this computer, which must see none of them.

### Large Memory in Files

The 50 MiB count a process's own memory, not the pages of a file it maps. So in the tunnel, `ios/Core/file_memory.rs`,
the Core's global allocator, keeps some blocks in temporary files, unlinked at once. `flc_file_memory` turns it on
before the Core opens; the app does not call it.

- A block of 256 KiB and more has a file of its own, gone when the block is. Measured in the simulator with the real
  Core, six clients and bodies of up to 6 MB, over starting points of 40 to 45 MiB: the peak was 58 to 70 MiB on the
  heap, past 50 every time, and 42 to 49 in files, never past it. Speed was the same.
- Of the blocks from 8 to 256 KiB, mostly network buffers, the heap holds 4 MiB, and what comes on top shares one file.
  Large downloads and browsing over 90 connections keep to the heap or just pass it. A burst of 260 connections peaked
  at 45.5 MiB without the file and 14.5 with it on iOS 27.2, and at 63.0 and 31.6 on iOS 18.6 with `HeapRelief`.
- A phone counts it the same: in the tunnel of an iPhone 18 Pro on iOS 27.3, 12 MiB of the process's own memory added
  12.0 MiB to the footprint, and 16 MiB in a file added nothing.
- The system writes a changed page to the disk after 10 to 20 s on a Mac, and after 25 to 30 on an iPhone Duo with
  iOS 27.3. A block that lives for less never gets there, and one rewritten all the time for 30 s was written once. So
  a block in the shared file takes the lowest free pages, and once 1 MiB past the last page in use is free, the file is
  cut off there and made as long as before. On that phone, five bursts of 31 MiB for 1.5 s each wrote nothing, and
  giving one back took 3 ms. Reserving a file's blocks ahead wrote every byte out and took 11 ms for 1 MiB, so it only
  looks for 256 MB of free disk instead.
- iOS counts the file pages a process changes, written to the disk or not, and leaves a disk writes report among the
  phone's analytics data past 1 GB in 24 hours. It does nothing else to the process. Opening the Core changes 38 MiB,
  40 s of browsing 1 to 4 more, and a burst as much as it puts in the file.
- With no file to be had, a full table or little disk, a block comes from the heap as before.
- Go's memory, for Tailscale, is not in it: its runtime maps its own.
- `MemoryLog` adds a `[Memory]` line to the Core's log, at info level, each time the footprint has moved by 4 MiB. Go's
  memory is most of `untagged`.

Before iOS 27 the heap also keeps the pages it has freed, and they count until it is asked for them. `HeapRelief` asks
every 10 s while the footprint is at 16 MiB or more. On iOS 18.6, browsing settled at 17 to 19 MiB instead of 25 to 29,
for 8 ms of work in a minute. iOS 27 gives them back by itself; iOS 26 was not measured and is treated as older.

## Battery

The processor time of the tunnel is small. What costs is waking the processor and the radio for connections that say
nothing, and a phone holds dozens of them. So the tunnel does without:

- TCP keep-alive. On iOS `lib/common/recipe.dart` sends `disable-keep-alive: true`; on Android the Core turns it off by
  itself. Upstream's default probes each idle connection every 15 s, and its rows are on the desktop's page only. A
  connection dropped without a word is noticed at its next use, as without a VPN.
- The timer of an idle direct connection. Upstream reads the byte counts of each one every second for as long as it
  lives. With `18-idle-reports` a second without a byte stops the timer, and the next byte starts it.
- Tests and scripts at a wake. The Core's clock stands still while the phone sleeps, so its cached addresses do not
  age: `wake()` drops the DNS connections and the cache, and leaves it there. `network.update` would also run the
  `network-changed` scripts and have each smart group forget its nodes and test them all. Upstream sends that only
  when the network has changed, and so does the path monitor.
- Frequent looks at its own footprint. It reads it every 5 s; `HeapRelief` counts these readings, so change both
  together.

In a stand-in tunnel in the simulator, with 70 silent connections of which 57 were direct, this took the wakeups from
2,864 a minute to 60. To check on a phone, Instruments' Activity Monitor counts the idle wakeups of `PacketTunnel`.

## Tailscale

The Core loads Tailscale from a Go library at run time, and upstream builds none for iOS. The fork builds it from
upstream's sources, and the pages and settings are upstream's.

- Go has no `c-shared` mode for iOS, so `tool/build_ios_core.sh` builds `concord/crates/tsnet/go` as a C archive and
  clang links that into `build/concord/<platform>/ConcordTsnet.framework`. It repeats the Go version, tags and flags of
  upstream's `build.sh` there: compare the two when that file changes.
- Runner embeds and signs the framework, since an extension may not carry one. The tunnel points `CONCORD_TSNET_LIB` at
  it before it opens the Core. It is loaded only once Tailscale is on, and only in the tunnel: a node runs while the
  engine does. Without the framework the VPN still works and the Tailscale page shows the load error.
- One line of the vendored `net/dns/manager.go` is replaced as it compiles, through Go's `-overlay`. On `GOOS=ios` that
  code refuses MagicDNS when it cannot read the system's resolvers; other platforms go on without them. A node that
  started signed in then worked but stayed on Connecting, with no subnet routes or exit node. The build stops when
  the line has changed: read the new code, then fix the replacement or drop it.
- The same overlay adds `ios/Core/tsnet_runtime.go`, which has Go collect at 25% growth and run on two threads. Measured
  in the simulator with six threads as the start, without a relay: idle went from 9.6 to 7.4 MiB, and 13.3 to 10.3 after
  traffic, for no more CPU. A `GOMEMLIMIT` of 10 MiB saved about 1 MiB more and took 2.5 times the CPU.
- Before that, on a phone, it held about 12 MiB of the tunnel's 26 MiB at idle, where the system kills the tunnel at
  50 MiB. MITM stops before that; see Memory watchdog in `architecture.md`. The simulator has no limit and no VPN: there it was checked in
  a stand-in process, against a local control server.
- What upstream leaves out on every platform is in `concord/docs/compatibility.md`, ping into the tailnet for one.

## The App's Name

The app is SwiftFlClash on iOS: in the two Info.plist files, in the VPN configuration `CorePlugin.swift` saves, on the
About page and in its text.

The ARB files keep saying FlClash, so that a merge does not conflict in seven languages. `localizationsOf` puts a mixin
over the generated class of each language on iOS, and the mixin replaces the name in the texts it overrides. When
upstream adds a text that names the app, the test fails until its key is in one of two places:

- shown on iOS: an override in the mixin and an entry in the test's `_renamed`.
- never shown on iOS, or about FlClash on another device, as `shareQrcodeTip` is: the test's `_keptKeys`.

A new language needs its class in `localizationsOf`; the test covers every supported locale and fails without it.

`appName` stays FlClash. The user agent, which some providers match, the WebDAV folder, and the names of backups and
logs are built from it, so renaming it would lose old backups. An exported MITM certificate keeps its file name too.

## The Logo

The mark is an S in the manner of upstream's F: one round-ended line at 30°, ending in the dot. The SVGs are the source,
written by hand; `generate_app_icons.dart` makes upstream's icons and does not touch them. The same path and circle are
in four places, so a change to the shape goes to all of them:

- `ios/Host/AppIcon.icon/Assets/`: the orange gradient on a white plate, or on a dark one for the dark style, and white on
  the dark plate for the tinted one. `ictool`, inside Xcode's Icon Composer, renders each style to a PNG.
- `assets/images/icon_ios.svg`: the mark alone, for the About page.
- `.github/assets/hero.svg`: the README banner.
- `ios/Controls/Assets.xcassets/Logo.symbolset/logo.svg`: the toggle's symbol. A symbol takes no strokes, so there the
  line is its outline, once each for the weights Ultralight, Regular and Black. With one weight alone, Control Center
  finds no image and leaves the button blank.

## The App's Size

- The app carries the rule data compressed: the Rule Data build phase makes `GEOIP.metadb.xz` and `GEOSITE.dat.xz` of
  `assets/data/`, 3 MB for 14. `RuleData.swift` unpacks one into the home when it is missing there, as the Core reads
  it from a plain file. When upstream adds a file to `initGeo`, add it to the phase.
- `--split-debug-info` keeps the names of Dart functions out of the app, 4 MB. A stack trace in a log then holds only
  addresses, which `flutter symbolize` reads with the symbols of that very build: keep them for each build others get.

## The Unsigned IPA

- `ios.yaml` is the only workflow enabled on the fork. Upstream's `build`, `issue-gate` and `pages` are disabled in the
  repository's Actions settings, not in their files, which would conflict. A workflow upstream adds later starts out
  enabled: ask the user whether to disable it.
- The workflow takes the Flutter and Go versions from `build.yaml`, so a merge moves them. Its runner and Xcode are its
  own: an SDK older than iOS 27 may lay the tab bar out differently on iPhone Duo. Move both together.
- The signer chooses the App Group, and signing tools leave the `AppGroup` key of `Info.plist` alone. So `Shared.swift`
  falls back to the groups of the embedded profile, in the app and in the extension alike.
- The app starts the tunnel as its own bundle ID plus `.tunnel`. The toggle is `.widget`, and the app works without it.

## The Control Center Toggle

`ios/Controls/` is a widget extension with one control, for iOS 18 and later; the app still runs on iOS 16. It stands in
for the Android tile and carries its own strings, in the app's languages.

- It starts and stops the VPN configuration the app saved, without the app or the Core, as the system's own switch does.
  It cannot make the first one: the system asks for consent to that in the app.
- `SetVPNIntent` waits until the tunnel is up, so one that fails to start turns the toggle back off. It is kept out of
  Shortcuts, which has an action of its own; both switch through `ios/Switch/VPNSwitch.swift`.
- A control shows its last value until told to reload. The tunnel does it as it starts and stops, since the app may not
  run, and the app does when the status changes, which covers a tunnel the system killed. WidgetKit costs the tunnel
  about 1.4 MiB, measured in the simulator.
- The simulator draws the control, after some seconds, but has no VPN to switch. Try that on a phone.

## Shortcuts

`ios/Host/Shortcuts.swift` has two actions, for the Shortcuts app, Siri, Spotlight and the Action button. They run in
the app's process, which the system starts in the background when the app is closed. On iOS 27.2 it connects the scene
too, so Dart comes up, and is suspended once the action is done. Count on neither.

- `SwitchVPNIntent` toggles the VPN, or turns it on or off, as the Control Center toggle does.
- `SetModeIntent` sets the outbound mode. `ModeWish` keeps the mode in the App Group twice, for the tunnel and for the
  app, and each takes its own once. A tunnel that runs is told to take it now, and so is an app that is open. Otherwise
  the tunnel takes it as it starts, after it replayed the profile, and the app as it opens. The app's own change of the
  mode drops what still waits for the tunnel.
- The tunnel hands it to its Core with `config.patch`, which the Core keeps for the next replay. The app goes through
  `changeMode`, as a tap does. No frame comes in the background, so `IosTunnelManager` reads the providers that send and
  save the change.
- Saved shortcuts name the actions, their parameters and the enum's raw values. Renaming any breaks them.
- Every phrase carries the app's name. The phrases are in `AppShortcuts.strings`, a file per language, since the build
  takes a string catalog for them only from iOS 17 on; `ios/Host/Localizable.xcstrings` has the rest.
- The question and the errors are put into words in the app (`String(localized:)`). As plain resources they came out
  in English, since another process shows them. After a reinstall the simulator shows the choices in English too,
  until it restarts.
- The simulator runs both, but has no VPN: the first says to start it in the app, the second reaches the app alone.

## Known Limits

- The extension is killed at 50 MiB. After a Concord update, try a large rule set on a phone; the measured sizes are in
  `architecture.md`.
- Links that import a profile and rules by network are not wired up on iOS.
- The iPad layout has never been run.
