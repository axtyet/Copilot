# ZeroOmega comparison and route-picker update

Reviewed against [ZeroOmega source c367db2](https://github.com/zero-peak/ZeroOmega/tree/c367db220e2a3af1c65e5afffa4cf42c949f2908) and its [Chrome Web Store listing](https://chromewebstore.google.com/detail/proxy-switchyomega-3-zero/pfnededegaaopdmhkdmcofjmoldfiped), which lists version 3.5.2. This is a source/product comparison, not a benchmark or an exhaustive security audit.

## Different responsibilities

| Capability | ZeroOmega | Linker Profile Launcher |
| --- | --- | --- |
| Configuration unit | Named proxy, Switch, PAC and Virtual profiles; these are proxy configurations, not Dia browser profiles | One fixed Linker node for each independently configured browser profile |
| Routing | Switch/PAC rules evaluate requests by URL/host and can use direct/system proxy configurations | A top-priority namespaced IN-USER rule fixes the browser profile to one exact node |
| Everyday controls | Toolbar quick switching and temporary domain rules | Website cards with exact-route requirements and explicit apply/restore actions |
| Resource failures | Can show failed-resource counts and help add conditions for those resource domains | Preflight checks the target, exact route, connection samples and live browser/native exit agreement; the optional current-session guardian blocks new requests and requests closure on detected failures |
| Configuration portability | Local backup/restore and sync implementations, including Gist/WebDAV in current source | Per-browser-profile local settings; no portable settings backup yet |
| Proxy transport | Configures browser proxy endpoints/PAC | Reuses Linker's proxy core and imported nodes; Linker itself remains independent of launcher logic |

Sources: [profile types](https://github.com/zero-peak/ZeroOmega/blob/c367db220e2a3af1c65e5afffa4cf42c949f2908/omega-web/src/partials/new_profile.jade), [quick switching and resource monitoring](https://github.com/zero-peak/ZeroOmega/blob/c367db220e2a3af1c65e5afffa4cf42c949f2908/omega-locales/en_US/LC_MESSAGES/omega-web.po), [temporary domain rules](https://github.com/zero-peak/ZeroOmega/blob/c367db220e2a3af1c65e5afffa4cf42c949f2908/omega-web/src/popup.jade), [backup/sync](https://github.com/zero-peak/ZeroOmega/blob/c367db220e2a3af1c65e5afffa4cf42c949f2908/omega-web/src/partials/io.jade), [PAC request inputs](https://github.com/zero-peak/ZeroOmega/blob/c367db220e2a3af1c65e5afffa4cf42c949f2908/omega-pac/src/profiles.coffee).

A domain/PAC rule is evaluated for the destination request. It does not by itself make all arbitrary cross-domain resources inherit a top-level website's chosen route. The earlier top-level-site/session requirement therefore remains distinct from ordinary rule switching.

Both extensions use the browser's proxy-control API. In one browser profile, only one extension's settings are effective at a time. The launcher already refuses activation when another extension or policy controls the proxy; it should present this conflict more clearly before the user applies a route. ZeroOmega can remain installed, but it should not be treated as a second active layer that the launcher can safely stack on top of.

## Implemented in 0.4.0

Settings and website bindings now share a searchable route dialog instead of long native node dropdowns:

- Search nickname, original name, protocol, country names/codes, city and subscription/source. Multiple search terms combine with AND.
- Combine measured-country and subscription filters, with an explicit unknown-region category.
- Store favorites and eight recent selections locally in the current browser profile. These UI preferences do not change route configuration, configuration generation or protected-tab state.
- Show original names alongside nicknames, source, protocol and last-known exit location. Duplicate nicknames retain distinct underlying node identities.
- Select by keyboard, cancel with one Escape press, and use the same dialog from the nested website editor without losing the form.
- Selection only edits the field. Applying the profile route remains a separate explicit action.

Display metadata comes from the CLI's masked node list and the optional, read-only `regions.json` cache under the CLI-reported Linker home. A missing, malformed or oversized cache leaves the nodes selectable with unknown regions. The bridge exposes only country/city/time/error-presence from that cache, never node credentials, server endpoints, IPs, organization details or raw error text. Cached location is only a finding aid; live launch/guardian checks remain authoritative. No new daemon API, Linker core change, network request, browser permission or remote dependency is required.

## Recommended follow-ups

1. **Proxy ownership status:** make another extension/policy taking control visible before activation. Provide a clear route back to the browser extension manager; never silently disable competing extensions.
2. **An explicit ordinary-browsing mode:** let users follow Linker's existing routing rules when they do not need a fixed-node guarantee. Keep this separate from protected launching, whose exact-node/exit assumptions must remain visible. A hidden fallback to direct or another node would violate those assumptions.
3. **Local diagnostics history:** retain a small history of launch refusals and guardian closures with their concrete reasons. Show effective ownership, exact node and latest exit check in one place.
4. **Portable settings backup:** export/import website definitions, thresholds and picker preferences, with validation and a preview. Browser-profile identity and authentication state should be recreated in the destination profile.

Linker already owns subscriptions and routing rules, so duplicating ZeroOmega's entire PAC/rule-subscription editor in the launcher would create two competing rule systems. The first priority is making Linker integration and the protected-launch workflow clear and reliable.
