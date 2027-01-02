# Maintaining the iOS Fork

This fork ships upstream's iOS client as SwiftFlClash, with its own name, more of the system's look, and fixes to how
the Core reads modules. Read this before merging upstream and before changing anything only the fork has. How the client
works is upstream's, in `architecture.md`; building is in `commands.md`, under iOS.

Two rules keep merges cheap:

- iOS code goes in files of its own, and a shared file gets only the few lines that reach it. Do not refactor, reformat
  or fix upstream code here along the way.
- The fork reproduces upstream. Correct an error of the Core's with a patch; leave a choice upstream made, such as its
  memory limits, and solve it in the profile. A patch that changes a choice needs the user's consent first.

## Where the Fork Differs

Files only the fork has, which upstream cannot conflict with:

- `ios/Fork/`: the tab bar, the two shortcuts, the window's style, the time asked for on leaving, script notifications,
  and `ForkPlugin.swift`, the channel to all of it. `lib/common/ios_fork.dart` is its Dart side and
  `lib/manager/ios_fork_manager.dart` joins it to the app's state.
- `ios/PacketTunnel/ScriptNotice.swift` and `services/tunnel/src/fork.rs`: the extension's part of the last two.
- `ios/TunnelRun/IPv6Offer.swift`: whether the system is given IPv6; see IPv6.
- `lib/widgets/app_navigation_dock.dart` and `lib/providers/tab_bar.dart`: the tab bar.
- `lib/common/ios_localizations.dart`: the app's name in upstream's texts.
- `lib/models/ios_theme.dart`: the defaults drawn in place of settings hidden here.
- `ios/Core/patches/` and `plugins/setup/setup_hooks/lib/src/ios_core_patches.dart`: see Changes to the Core.
- `ios/Fork/SwiftIcon.icon` and `assets/images/icon_ios.svg`: the logo. Upstream's icon stays beside it, unused.
- `ios/Config/Fork.xcconfig`: the name SwiftFlClash and the extensions' identifiers `.tunnel` and `.widget`.
- `.github/README.md` and its English copy `.github/README_en.md`. GitHub shows the first instead of the root one, which
  is upstream's.
- `.github/workflows/ios.yaml` and `.github/ios_signing.md`: the unsigned IPA.

`concord/` and `plugins/prism_ui` are upstream's submodules, unmodified. Never commit inside them for iOS.

Shared files the fork edits. After a conflict, or when upstream moved the code elsewhere, the right column must hold:

| File | What must survive |
|---|---|
| `ios/Config/App.xcconfig`, `ios/Runner.xcodeproj/project.pbxproj` | includes `Fork.xcconfig`; the `Fork` folder in the app's target, `SwiftIcon` as its icon, the extensions' identifiers from the variables |
| `ios/Runner/Plugins/TunnelManager.swift` | the provider's identifier ends in `.tunnel` |
| `ios/Runner/AppDelegate.swift` | registers `ForkPlugin`, and `ScriptNoticeCenter` before the launch ends |
| `ios/Runner/Info.plist` | the languages for the system's Settings |
| `ios/PacketTunnel/PacketTunnelProvider.swift`, `ios/PacketTunnel/Tunnel.swift`, `ios/Shared/TunnelGroup.swift`, `services/tunnel/src/platform.rs`, `services/tunnel/src/run.rs` | the asks `notice` and `coreIpv6`, and the message `modeWished`; the network is set through `IPv6Offer` |
| `ios/TunnelRun/NetworkSettings.swift`, `services/tunnel/src/session.rs` | `refuseIpv6` of the network and `ipv6` of the Core are read |
| `ios/Shared/TunnelControl.swift`, `ios/Widget/` | the control's kind `vpn`, its name and its symbol |
| `lib/application.dart` | `IosForkManager` under `VpnManager`; the theme goes through `drawn` |
| `lib/common/app_localizations.dart` | texts come from `localizationsOf`; a saved language is not read on iOS |
| `lib/manager/app_manager.dart` | no `PRE` corner banner on iOS |
| `lib/pages/home.dart`, `lib/manager/app_manager.dart`, `lib/manager/theme_manager.dart`, `lib/providers/actions/theme.dart`, `lib/providers/state/navigation.dart`, `lib/providers/config.dart` | the tab bar, below |
| `lib/views/theme.dart`, `lib/views/theme_color.dart`, `lib/views/theme_summary.dart`, `lib/views/tools.dart` | the settings hidden or replaced; see Settings on iOS |
| `lib/views/about.dart` | the fork's name, logo and links, with upstream's project below |
| `lib/providers/actions/system.dart` | `openAppSettings` opens the app's page in the system's Settings |
| `lib/pages/editor_view.dart`, `plugins/code_forge/lib/code_forge/code_area.dart` | the editor's keyboard follows the theme |
| `plugins/setup/setup_hooks/lib/src/ios_core.dart` | builds the workspace `patchedConcord` returns; the certificate carries the app's name |
| `.github/ISSUE_TEMPLATE/` | the forms ask about iOS only and link to the fork's Telegram group; keep upstream's file names, which `issue-gate.test.js` reads |

List the current set with `git diff --stat --diff-filter=M origin/main HEAD`.

## Merging Upstream

`origin` is upstream, read only for us; the fork is the other remote. It has two long-lived branches:

- `main` mirrors upstream. Never commit to it or merge the iOS work into it; it only fast-forwards, with
  `git push <fork> origin/main:main` or Sync fork on GitHub.
- `ios` holds the iOS work and is the default branch, so its README, its manual workflow runs and any schedule are the
  ones GitHub uses. Upstream is merged into it, not rebased under it, since it is published.

Commit and push only when the user asks. A push to `ios` that changes more than Markdown starts a build and cancels the
one still running.

1. Start on `ios` with a clean tree, then `git fetch origin` and read `git log --oneline HEAD..origin/main`.
2. `git merge --no-commit origin/main`. In a conflict take upstream's side, generated and lock files included, then put
   back what the table above asks for. Then `git submodule update --init --recursive`.
3. Check the pins against the local toolchain: `concord/rust-toolchain.toml`, and Flutter in `project.md`. A checkout
   may carry a private toolchain in a git-ignored directory; use that one, and install nothing globally unless told to.
4. If the `concord` pointer moved, go through Changes to the Core.
5. `flutter pub get`, then the code generation in `commands.md`.
6. Look for what upstream added that iOS has a way of its own for: `git diff HEAD -- lib` before the merge is committed.
   A new text that says FlClash fails `test/l10n/ios_localizations_test.dart`; see The App's Name.
7. Run `flutter analyze --no-fatal-infos`, the format check, the full `dart run tool/test.dart`, `cargo test` in
   `services/tunnel`, and the RunnerTests of `commands.md`. No Dart test runs as iOS, since `system.isIOS` is false
   there, so a green suite does not cover the lines in the table.
8. On a phone, over an install of the version before: the profiles and settings are still there; start and stop, delay
   tests, a switch between Wi-Fi and cellular, waking from the lock screen, the tab bar, the Control Center toggle and
   both shortcuts. Installing over the app stops a running VPN.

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
- `NavigationDock.insetOf`, `NavigationDestination`, `GlyphPainter` or `Glyph` changed in `prism_ui`: these are all
  the bar uses from it, in `app_navigation_dock.dart`.
- The floating navigation bar and liquid glass settings: they have no effect on iOS and are hidden there.

### Checking It

- The Dart tests pin what crosses the channel, the placement and the destinations. The Swift side has no tests.
- Look at it in an iPhone Duo simulator in all four postures, then switch tabs, open a dialog and a sheet over the bar,
  push a page, and change posture with a page pushed. Closed, a pushed page hides the bar; open, it stays.
- Look at iOS 18 too: upstream's floating bar, clear of the last row. Boot one simulator at a time.
- `simctl io screenshot` fails on iPhone Duo; take the picture from the Simulator app or a tool of your own.
- The disclaimer at the first run is the user's to accept, not an agent's.

## Settings on iOS

Upstream hides what iOS cannot carry out, by `HostFeature.of`. The fork hides more, or puts something else in its place:

| Setting | On iOS |
|---|---|
| Language | the app's page in the system's Settings has it, by `CFBundleLocalizations` and `UIPrefersShowingLanguageSettings` |
| Text scale | the system's text size counts, with the one it keeps for a single app |
| Font, filled list icons, liquid glass, navigation bar | the defaults look most like iOS; the bar follows the system's version |
| The theme color that follows the system | iOS has no accent color to follow. One saved before counts as the default color |
| The `PRE` corner banner | the fork builds as `pre` for good, so it would mark every release. `DEBUG` still shows |

A text scale, font, icon style or glass saved before or brought by a backup is kept but not drawn: `drawn` in
`lib/models/ios_theme.dart` puts the defaults in their place.

The theme mode goes to the system too: `WindowStyle.swift` sets it on the window, or the file and photo pickers would
stay light over a dark app.

Auto run and on-demand rules are upstream's. Versions before upstream had a client kept an Always On switch in the
app's own defaults: `ForkPlugin` tells it once, and `IosForkManager` turns the rules on. Drop both
once nobody updates from 0.9.7 any more.

### Leaving the App

Upstream holds an edit back before it reaches the Core, for up to 10 seconds. iOS suspends the app about a second after
the user leaves it, so the edit would wait until the app is opened again. `BackgroundTime.swift` asks the system for 20
seconds to finish.

### Script Notifications

What a script says with `$notification.post` comes as a system notification, also with the app closed.

- `fork.rs` watches the Core's events in the extension and hands each `scriptNotification` to `ScriptNotice.swift`,
  which posts it. The same words again replace the notification that said them.
- An extension posts with the app's permission and cannot ask for it. So `IosForkManager` has the app ask, once a tunnel
  runs with MITM on and a module that has scripts. The system asks the user only the first time.
- While the app is open its own banner, upstream's, shows the text. `ScriptNoticeCenter.swift` keeps the system's banner
  back then and leaves the notification in the list.
- A tap opens the address the script gave, `http` and `https` only, as upstream's banner does.
- The simulator has no VPN. On a phone, run a module whose timed script posts every minute, and lock the screen.

## IPv6

Some apps look up their servers on their own and try IPv6 wherever the system has an IPv6 route. Once that is refused
a few never go on over IPv4 and stay offline. Upstream gives the tunnel IPv6 even where it is off, for the Core to
refuse it (`refuseIpv6`), since iOS could send it around the tunnel.

`IPv6Offer` gives the system no IPv6 address, route or resolver unless all three hold, and follows the last two as the
tunnel runs:

- IPv6 is on among the VPN's settings (`takesIPv6`);
- the Core has `ipv6` on, which `fork.rs` tells with the ask `coreIpv6`;
- the network below routes IPv6. A Wi-Fi may hand out local addresses alone.

Measured on iOS 27 with a Wi-Fi that routes IPv6: without it a connection to an IPv6 address fails with
`No route to host` and does not go around the tunnel. Older systems and cellular are not measured.

To check: with IPv6 off, an app that resolves on its own, such as a messenger, connects on a Wi-Fi that has IPv6.

## Shortcuts

`ios/Fork/Shortcuts.swift` has two actions, for the Shortcuts app, Siri, Spotlight and the Action button, from iOS 16
on. They run in the app's process, which the system starts in the background when the app is closed.

- `SwitchVPNIntent` toggles the VPN, or turns it on or off, through `TunnelSwitch`, as the Control Center toggle does.
- `SetModeIntent` sets the outbound mode. `ModeWish` keeps the mode in the App Group twice, for the tunnel and for the
  app, and each takes its own once. A tunnel that runs is told to take it now, and so is an app that is open. Otherwise
  the tunnel takes it as it starts, and the app as it opens. The app's own change of the mode drops what still waits for
  the tunnel.
- The tunnel hands it to its Core with `config.patch`. The app must take it too: it composes the config anew as it
  opens, from its own settings.
- Saved shortcuts name the actions, their parameters and the enum's raw values. Renaming any breaks them.
- Every phrase carries the app's name. The phrases are in `AppShortcuts.strings`, a file per language, since the build
  takes a string catalog for them only from iOS 17 on; `ios/Fork/Localizable.xcstrings` has the rest.
- The question and the errors are put into words in the app (`String(localized:)`). As plain resources they came out in
  English, since another process shows them. After a reinstall the simulator shows the choices in English too, until it
  restarts.
- The simulator runs both, but has no VPN: the first says to start it in the app, the second reaches the app alone.

## Changes to the Core

`ios/Core/patches/` holds every change, a patch file per topic. `ios_core_patches.dart` applies them in the order of
their names to copies of the files they name, in `build/concord/patched`, and links to the submodule for the rest. A
folder there, as `jaq-json`, patches the crate of that name, which Concord takes from the registry. The build stops at a
patch that no longer applies. A stop is not proof that upstream did the same: read its new code, then bring the patch up
to date, or drop it.

| Patch | What it is for |
|---|---|
| `04-protocol-rules` | `PROTOCOL,TLS` and `PROTOCOL,HTTP` |
| `05-script-requests` | `$httpClient` and `$task.fetch` |
| `06-script-environment` | what a script finds: `$environment`, `$loon`, `$task`, timers, bytes |
| `07-jq`, `jaq-json/like-jq` | jq edits that act as jq 1.8 does |
| `08-bodies` | bodies whose coding is mislabelled, cut short or doubled |
| `09-connections` | plain HTTP on listed ports, answers for a host no server has, lenient replies |
| `10-fields-and-patterns` | quotes and regular expressions as the four apps read them |
| `11-loon-lines` to `14-surge-lines` | the lines of one format each; `14` has the rules all share |
| `15-refused-entries` | a module's host entry the profile refuses, or a `GEOSITE` category the data lacks, goes alone |
| `16-inline-script-check` | `mitm.readModule` finds the scripts a module carries inline |
| `17-pattern-memory` | a module's patterns without the cache each used one kept |
| `18-listening-interface` | ports that this phone's own apps reach while LAN access is on |

To change them: clone `concord/` outside this repository, `git am` or apply and commit each patch, edit, then write the
differences over the files. `05` to `16` build on each other, so the ones after one may need new context. Unit tests
stay out of the patches: some of upstream's own fail where a patch changes what they pin.

To drop one, delete its file, its row and its text here, then build and check again.

**Listening ports.** iOS ties a socket the extension binds to every address, once its tunnel is up, to the interface of
the network, and a connection from the phone's own loopback then times out. With LAN access on, the Core listens that
way, so every app that follows the VPN's system proxy to `127.0.0.1` stayed offline. The patch lifts the tie once the
socket listens. A socket bound to `127.0.0.1`, or opened before the tunnel is up, never had it. To check on a phone:
switch on LAN access and the VPN's system proxy, start the VPN, and open apps that use the system's HTTP client.

**`PROTOCOL,TLS` and `PROTOCOL,HTTP`.** A Stash module may close the TLS on a host's port 443 that MITM does not
decrypt, or what is neither, so that an app falls back from a protocol of its own to HTTPS, which the module can read.
Upstream ignores such a rule.

- `mitm/module/rule.rs` turns them into `NETWORK,TLS` and `NETWORK,HTTP`, two values the fork adds to `NETWORK`.
- MITM tells what a connection speaks from its first byte and hands that on in `Offer::Declined`. A TLS record that
  holds no ClientHello, as an app's own protocol may send, counts as TLS. A client that sends nothing counts as neither.
- A request MITM decrypted counts as HTTP. Stash's documentation does not say so, but a module that closes a host's TLS
  still has scripts for that host.
- A connection MITM did not look at, or a UDP one, is undecided: neither the rule nor its `NOT` matches.
- To check: give the module `mitm.readModule` reads the line `AND,((DOMAIN,a.test),(PROTOCOL,TLS)),REJECT`. Upstream
  lists it under `ignored`, with the reason `ruleType`, until it reads it.

**A module's patterns.** Each pattern that was tried once keeps its regular expression for as long as the profile runs,
some 85 KB, and most of that is the cache of a lazy DFA. The change builds them without one, 24 KB each, but for those
of bodies, where it pays off.

**Modules of four apps.** Patches `05` to `15` come from reading some 2,400 published modules for Surge, Loon,
Quantumult X and Stash. Each fixes a line or a script that the app a module was written for accepts and upstream ignored
or ran otherwise.

- To see whether upstream still needs one, give `mitm.readModule` of upstream's own Core, on a desktop, a module with
  the lines its patch names, and read `ignored` and `issues`. What a rule does shows only in a request.
- A bad entry costs that entry, never the module or the profile.
- An app's own quirk stays with its format. An empty body goes past a Quantumult X script only, and a bare `hostname`
  covers the ports its rules name only there.
- Left as upstream has it: `$httpAPI` and `$network` beyond their shape, `?` in `[Host]`, `event-name=notification`, and
  QUIC, which no module can decrypt here.
- In `redir-host` mode a connection goes by the name last resolved to its address, so a listed host that shares one with
  another may pass undecrypted, and a module works by turns. The profile's `fake-ip` mode or its sniffer, with
  `force-dns-mapping`, is the answer, not a patch.

Until upstream had a client the fork ran scripts in a Web View outside the extension, kept large blocks in files and
returned freed pages itself. All of that is gone: scripts run in upstream's QuickJS within the limits of
`concord/docs/usage.md`, where a script too large for them is skipped. The history before that merge has the code.

## The App's Name

`APP_NAME` in `ios/Config/Fork.xcconfig` is SwiftFlClash: the home screen, the VPN configuration and the certificate
take it from there. The About page and the app's texts say it too.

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
written by hand; `tool/generate_app_icons.dart` makes upstream's icons and does not touch them. The same path and circle
are in four places, and a change to the shape goes to all of them:

- `ios/Fork/SwiftIcon.icon/Assets/`: the orange gradient on a white plate, or on a dark one for the dark style, and
  white on the dark plate for the tinted one. `ictool`, inside Xcode's Icon Composer, renders each style to a PNG.
- `assets/images/icon_ios.svg`: the mark alone, for the About page.
- `.github/assets/hero.svg`: the README banner.
- `ios/Widget/Assets.xcassets/FlClash.symbolset/FlClash.svg`: the toggle's symbol. A symbol takes no strokes, so there
  the line is its outline, once each for the weights Ultralight, Regular and Black. With one weight alone, Control
  Center finds no image and leaves the button blank.

## The Unsigned IPA

- `ios.yaml` is the only workflow enabled on the fork. Upstream's others are disabled in the repository's Actions
  settings, not in their files, which would conflict. A workflow upstream adds later starts out enabled: ask the user
  whether to disable it.
- It runs upstream's packager and takes the Flutter version from `build.yaml`. Its runner and Xcode are its own: an SDK
  older than iOS 27 may lay the tab bar out differently on iPhone Duo. Move both together.
- The app starts the tunnel as its own bundle ID plus `.tunnel`. The toggle is `.widget`, and the app works without it.

## Known Limits

- The system kills the extension at 50 MiB. After a Concord update, try a large rule set and a few modules on a phone.
- Upstream's `Runner.entitlements` asks for Access Wi-Fi Information, which rules by network need. The signer's App ID
  must have it.
- The iPad layout has never been run.
