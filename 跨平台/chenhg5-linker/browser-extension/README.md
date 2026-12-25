# Linker Profile Launcher (macOS prototype)

A Manifest V3 extension for Dia / Chromium. Each **independent browser profile** uses a fixed local proxy identity. Linker's existing `IN-USER` rules route that identity to one exact node. The launcher opens a website only after a fresh, fail-closed preflight succeeds. An optional, default-on continuous guardian protects launcher-created tabs in the current browser session. Version 0.5 includes a Linker-styled interface, a searchable route picker and an opt-in local Agent API.

## Install

1. Open Linker and leave its core in **rule** mode.
2. Run `python3 native/install.py`, or double-click `安装本机组件.command`. This copies the extension to `~/Library/Application Support/Linker Launcher/extension` and registers a restricted native messaging bridge for Dia and Chrome. It does not enable a route or change system proxy settings.
3. In the intended Dia profile, open the extension management page, enable **Developer mode**, and choose **Load unpacked**. Select the installed `extension` folder above.
4. Click the extension's toolbar button, then open **Settings**. Choose a node, name the profile, and apply its route. This adds/replaces one `IN-USER,dia_<profile-id>,<node>` rule at the top of Linker's rules. The rule operation reloads the core through Linker's normal CLI; use the button when ready for that change.
5. Add/edit website cards. Each binds an exact node and optionally a two-letter exit country. Use **Check and open** to launch.
6. With continuous guarding enabled, the tab is registered before its first website navigation. Recognizable child tabs inherit the same guard. A bad route, changed exit, failed health check, excess latency/jitter or local bridge disconnect triggers request blocking and tab closure; the launcher records the reason.

Install the same extension in each genuinely independent Dia profile, then configure each separately. Storage is local to the profile, never `storage.sync`. Profile data-sharing options must not merge the underlying browser contexts. Installation, route selection and a live browser exit have been checked in Dia, with separate profile configuration observed. Full multi-profile, restart and protocol coverage still needs acceptance testing on the target installation; isolated Chromium tests are not a substitute for those checks.

## Interface

The layout follows the desktop hierarchy, system typography, restrained controls and adaptable appearance described in [Apple’s macOS Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos). This remains a web extension, not a native macOS application. Website cards keep the primary **Check and open** action visible; editing/removal live in each card’s More menu. Profile routing and connection thresholds are grouped in Settings. Press `/` to search websites and `Escape` to dismiss dialogs. Guardian scope and lifecycle limitations remain available from **Guard coverage** and the home-page help link.

No remote favicons, fonts or UI libraries are loaded. The design uses system fonts and local SVG symbols. Light/dark appearance follows the browser’s preference, focus indicators support keyboard navigation, and reduced-motion preferences suppress transitions.

### Routing scope

Enabling a fixed route changes the browser proxy for the **current independent profile**. All web requests that use that profile’s proxy follow its selected node, including websites opened manually. Other independent profiles require their own installation and configuration. The namespaced `IN-USER` rule is intentionally placed before ordinary domain/process rules, so this mode does not automatically send domestic websites direct or choose a different node according to those rules. Only launcher-created tabs and attributable children receive continuous guarding; fixed-route scope and guarding scope are different.

Version 0.3.1 reuses the main Linker app’s nested-L mark, neutral light/dark surfaces and mist-blue accent from [`web/src/index.css` on Linker main](https://github.com/chenhg5/linker/blob/d75a98a/web/src/index.css). Primary browser text is larger than the compact desktop layout: 15 px base, 14 px controls/body copy and 13 px secondary labels. Routing scope is also explained next to the profile settings.

## Finding a route

Version 0.4 replaces node dropdowns in Settings and the website editor with a shared searchable picker. Search nicknames, original names, country/city or subscription; combine country and source filters; and pin favorites or revisit recent selections. Country information is last-known metadata from Linker’s local exit-region cache, not a name-based inference or a promise of current availability. A missing cache never hides nodes. Choosing a row changes only the form field; applying the profile route is still a separate action.

See the [ZeroOmega comparison and capability recommendations](docs/zeroomega-comparison.md) for the differences between ordinary rule switching and protected launching.

## Agent API

Version 0.5 adds an opt-in local Agent interface. The installer registers a separate native messaging host and installs `~/.local/bin/linker-launcher`. In the intended browser profile, enable **Settings → Agent interface → Allow local Agent access**. It is off by default. No new browser permission or HTTP listener is added.

```sh
linker-launcher guide
linker-launcher schema
linker-launcher profiles
linker-launcher status --profile p_EXACT_PUBLIC_ID
```

Agents can read safe profile state, nodes and saved websites, then plan/apply website, route, policy and guard settings through the extension's existing handlers. Mutations default to dry-run plans; `--apply` executes them and `--if-generation` rejects stale plans. Calls require an exact public profile ID. Website launch uses the same preflight and guardian as the UI. Disabling Agent access disconnects the interface; it does not change the current route. The launcher tab need not stay open while access is enabled, but the browser must be running.

See the complete [Agent instructions and API contract](docs/AGENT.md), also installed at `~/Library/Application Support/Linker Launcher/AGENT.md`. The native connection uses a per-OS-user private Unix socket, with 0700 directory/0600 endpoints. This trusts programs running as the same local OS account, not websites or remote machines. It exposes no arbitrary shell, JavaScript evaluation, daemon token, proxy authentication identity or private browser-tab enumeration. An interrupted/timed-out write may have an unknown outcome; inspect state before retrying.

## What the gate checks

- The configured profile node equals the website's bound node. It never silently changes routes.
- Linker is running in rule mode, its authenticated browser entry is still the expected loopback address, and the profile's `IN-USER` rule precedes all other rule types. Other profile identities may precede it.
- A route explanation resolves to the exact bound node.
- Three to five fresh connections to the website succeed. Defaults: three samples, six seconds per sample, each at most 2500 ms, and max-minus-min latency at most 1000 ms. HTTP 4xx/5xx, timeouts, TLS errors and connection failures block launch. HEAD is used, with a small GET fallback for 405/501. Redirects are limited and retain proxy routing.
- A live Cloudflare trace through that proxy provides the exit IP/country. The real browser profile independently fetches its own trace. Both must agree, and the optional country constraint must match. Rotating-IP nodes may be conservatively rejected.
- The extension still controls the exact browser proxy, non-proxied WebRTC UDP is disabled, and speculative preconnections are disabled.
- Profile settings, Linker configuration and browser proxy are revalidated immediately before opening the tab. A final check older than ten seconds is rejected.

On browser startup or extension reload/update, a previously enabled profile reapplies its saved proxy and privacy settings only when the extension is allowed to control the proxy. It does not take over from a conflicting extension or enterprise policy. The launch gate still verifies the effective settings independently.

Only the final successful path navigates the tab to the website. Guarded launch creates an inactive blank tab, arms the guardian, then navigates; any setup failure removes the blank tab. Errors do not fall back to DIRECT or another node. Native-messaging requests are restricted to ping, snapshot, configure, validate, preflight and watch; there is no arbitrary shell/API passthrough, and the daemon API token never enters browser storage. Linker needs no new endpoint, extension-specific logic or app upgrade.

## Continuous guardian

- Scope: tabs opened by this launcher **during the current browser session**, plus child tabs attributable through `openerTabId` or `webNavigation.onCreatedNavigationTarget`. Unrelated manually opened tabs are left alone. Navigating a protected tab to a different origin does not detach its protection.
- Approximately every five seconds, a bounded native check verifies the live rule and proxy entry, samples each protected site's health URL, and obtains a shared fresh exit IP/country. The real browser fetches its own exit trace. The pinned launch exit, browser exit and native exit must agree. Each ongoing health sample must satisfy the configured latency limit and change-from-previous-sample jitter limit. A rotating exit IP can deliberately cause a conservative closure.
- Proxy-setting/privacy changes, proxy errors and attributable request errors trigger additional event-driven checks or immediate closure. Expected aborts and `ERR_BLOCKED_BY_CLIENT` are ignored to avoid treating ordinary ad blockers as connection failures.
- Before closing, the guardian installs high-priority, tab-scoped declarative request blocks, including main frames and WebSocket handshakes. It then requests tab closure and records the reason. If closure fails, the quarantine remains and later checks retry. Family-related child tabs close with the parent when a guard trips.
- A dedicated native messaging connection keeps the service worker alive while tabs are guarded; a 30-second Chrome alarm is a fallback wake-up. With no protected tabs, both are stopped. A same-browser service-worker restart invalidates saved checks and quarantines/closes known protected tabs rather than silently trusting stale state.
- Limits: 32 protected tabs and eight distinct launcher websites per profile. Switching/reapplying a profile route, restoring the original proxy, disabling guarding or changing detection policy closes the affected protected pages first. Reopen through the launcher to obtain a fresh authorization.

This is best-effort browser guarding, **not a zero-leak firewall**. The five-second schedule is not a hard response-time guarantee: network timeouts, OS sleep, browser scheduling and worker failures add delay. Requests can occur between a route failure and detection. DNR does not revoke in-flight traffic or inspect messages on already established WebSockets; closing the tab terminates tab-owned connections. Background ServiceWorkers, detached downloads and unidentifiable popup/navigation paths may outlive a tab or lack a usable tab ID. No claim is made that these are completely covered.

After a **full browser restart or extension reload/update**, tabs previously opened by the launcher are not automatically re-enrolled in this prototype: Chrome clears extension session storage on those lifecycle transitions. Close them and reopen through the launcher. The extension cannot promise that restored pages make no requests before extension startup. Extension disable/removal, a browser crash or the local user overriding extension operation is outside this guardian's guarantee. This differs from a same-browser service-worker restart, where session storage remains and known guarded tabs are quarantined/closed.

## Boundaries

When guarding is off, this is only a **launcher gate**. With guarding on, the scope and detection limits above apply. It does not protect manually typed URLs, links opened elsewhere or pre-existing unrelated tabs. It checks transport availability and configured routing, not account entitlement, successful login, CAPTCHA completion, AI model availability, or every third-party API used after loading. A rejected health check can be caused by a website refusing HEAD/automation or returning 401/403/429; the UI reports that failure. A custom health URL must share the website's origin. Preflight sends read-only network requests before opening a tab, but does not execute page JavaScript. Automatic closure can discard unsaved page state, as implied by the requested close-on-failure behavior.

The WebRTC setting limits non-proxied UDP; it is not a guarantee that every browser/native protocol is covered. Inspect worker, iframe, WebSocket, download, login redirects and restart behavior in the target Dia profiles before relying on them. No TLS interception or custom trust certificate is installed by this package.

**Restore original proxy** clears only settings owned by this extension. It leaves the namespaced Linker rule in place to avoid a global core reload on disconnect. To remove that unused rule later, use Linker's rule management. Disabling/removing the extension also releases its browser settings. The system proxy and its port (for example 10808) are independent of the authenticated `browser_listen` entry and must stay unchanged.

## Develop / verify

No build step or runtime npm dependency is needed. `npm test` runs JS gate and Python bridge checks. Add `LINKER_TEST_BINARY=/absolute/path/to/linker` to also run the real CLI/core integration test; it creates an independent `LINKER_HOME`, synthetic nodes and free ports, preserves the existing OS proxy, and shuts down only its own temporary daemon. Browser integration tests use `playwright-core` (set `PLAYWRIGHT_MODULE` to its module path and `CHROMIUM_EXECUTABLE` to a Chromium-for-Testing binary, or install it locally). Run `npm run test:e2e`. For the shorter interface acceptance checks and light/dark/responsive screenshots, run `node tests/e2e.cjs --ui-only` with the same environment variables. Tests use isolated user-data directories, local synthetic websites/proxies, synthetic credentials and mock Linker CLI state, never the user's real profile, nodes or system proxy.

From the repository root also run `make vet` and `make test` as required by the repository. The desktop app is not changed by this prototype.

Native messaging manifests are registered under the browsers' `User Data/NativeMessagingHosts` directory, following Chromium's user-data path convention. The extension ID is fixed by the public key in its manifest; no private signing key is distributed.
