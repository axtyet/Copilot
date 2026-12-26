# UI smoke test

`smoke.cjs` runs the built UI (`internal/webui/dist`, the copy embedded in
the app) against a real daemon in Chromium, the way the desktop app does:
one origin serves the UI and forwards `/v1` to the daemon.

```bash
cd scripts/ui-smoke && npm ci && npx playwright install chromium   # once
make ui-smoke                                                       # builds bin/linker, then runs it
UI_SMOKE_DIR=/tmp/ui-smoke make ui-smoke                            # keep output in a known folder
UI_SMOKE_WEB=1 node scripts/ui-smoke/smoke.cjs                      # the LAN web UI (router), after make build
```

With `UI_SMOKE_WEB=1` the daemon also serves its LAN web UI
(`--web-addr`) with a test password, and the browser goes through it instead:
the sign-in page in both themes and widths (`web-login-*.png`), a wrong
password, signing in, every check below with that session, and **Sign out**
in Settings (`web-settings-signout.png`).

Accent colours (`accent-*` checks): a colour a browser chose before Linker kept it is handed to Linker once, and Linker's wins when it already has one; each colour is chosen in Settings in light and dark at both widths, checking `--accent` on `<html>`, Linker's setting, a second window following it and no sideways scroll; with the system theme the swatches follow a light/dark change; a failed save shows Linker's colour again; another setting changed right after the accent leaves it, and a setting changed elsewhere, as they are; the Settings hint is checked in three languages.

Nothing leaves the machine: the daemon gets a temporary home and free
local ports, its nodes point at a local port nobody listens on (the core
starts, traffic goes nowhere), and the update check is pointed at a local
stand-in (`LINKER_UPDATE_API`). It does not touch your real profile.

## Checks

- Every page (Home, Locations, Apps, Devices, Sites, AI, Settings, Policies,
  Requests, Stats, Rules, Subscriptions, Diagnostics, Profile, Network
  audit), in light and dark at 1100 and 860 px wide: no console errors, no
  uncaught page errors, no failed or 5xx requests, no error screen, and
  nothing that scrolls sideways (the page or any scrolling element).
- Switching mode on Home (global, direct, rule), checked against
  `GET /v1/status`.
- Home's exit IP: masked by its eye button and still masked after a
  reload (the choice is kept in the browser), then shown again; the
  exit location is a stand-in, as the fixture's lines reach nothing.
  `home-exit-ip-shown.png` and `home-exit-ip-hidden.png` are always kept.
- Home's Line card (two lines) and Fastest lines (one each) with long names
  that differ only at the end: each loses its middle, keeps its end, fits at
  1100 and 860 px, and has the whole name as its tooltip
  (`home-long-names-*.png`).
- Lines: the Automatic (fastest) row, offered and added, then chosen: no
  taller than a line's row and its outline not cut off at the top, in Chinese
  and English (`lines-auto-chosen-*.png`).
- Sites: the AI tools line menu shows the last ChatGPT, Claude and Gemini
  checks under each line, other categories' menus do not; with no result it
  offers a check and sends no request before the click (the check's answer is
  a stand-in). `sites-ai-lines-*.png` and `sites-ai-check-*.png` are always
  kept.
- Apps: with Magpie on the computer (made up), one click gives it a listener
  of its own on the AI tools route; its address is copied, its line changed
  and the port removed from the same card; the offer closes and stays
  closed after a reload. `apps-magpie-offer-*.png` and
  `apps-magpie-port-*.png` are always kept.
- Apps: block when Linker is off, with the Windows state made up (the
  daemon here cannot block apps): a lock button on every row but Linker's,
  the popover with its switch, Direct apps' switch disabled with the note,
  turning one on, the "was updated" notice and its Confirm, and Home's
  line when Linker is off, in English and Chinese at 1100 and 860 px.
  `apps-block-*.png` and `home-apps-blocked-*.png` are always kept.
- Home's status chips (IPv6, LAN access, DNS) open Settings at their row,
  scrolled into view, opened out of the folded Advanced section and
  flashing; turning IPv6 off shows as Off on Home.
- Migration from a fake foreign application's home: unreadable entries remain
  visible, previews expose no credentials, checking again invalidates the preview,
  Home can apply a migration with a recovery point, and source bytes/mtime remain
  unchanged. Four `migration-*.png` screenshots are retained for review.
- Surge configuration file detection and dry-run preview in all four display
  combinations, including skipped options, preview invalidation and overflow.
  The four `surge-import-*.png` screenshots are always retained for review.
- An encrypted backup download: credentials turn encryption on, different
  passphrases keep Download off, the file is a `.linker-backup.enc` without
  the node credential or the passphrase in it; importing it asks for the
  passphrase, a wrong one says so, the right one previews. The four
  `backup-encrypt-*.png` and `backup-unlock-*.png` screenshots are always
  retained for review.
- The Profile page's Check and Save result is pinned above the editor, not a
  toast: twelve override warnings show as one "12 override warnings" line
  that opens to the list, unknown keys as another, and no warning toasts
  appear (#293). `profile-result-check.png` and `profile-result-saved.png`
  are always kept.
- Policy groups from the page (#295): **New group** makes a fallback group
  of two lines tested every 5 minutes; **Edit** renames it and lists the
  rule that follows; **Delete** is refused while that rule uses it, naming
  the rule, and deletes it once nothing does. `group-editor-new.png`,
  `group-editor-rename.png` and `group-delete-in-use.png` are kept.
- The main group made automatic on the Policy groups page: the editor says it
  keeps its list (`main-group-automatic.png`), an automatic group without
  DIRECT is added and chosen, and the Lines page still shows both lines. A
  profile that has no group to choose lines in says the lines are still
  there and brings them back with one click (`lines-lost-<width>-<theme>.png`).
- Adding a rule with the Rules page form (it must land after the device
  rule) and removing it.
- Routing a site from the Sites page, checked against `GET /v1/sites`.
- Direct by default, chosen apps on a line (#314): in Direct mode the Apps
  page's **Direct, except the apps I choose** switches to Rule mode with
  everything else direct (checked against `GET /v1/status` and
  `GET /v1/sites`); an app without a choice then shows as Direct, and
  **Home choice** sends `proxy` (`apps-direct-except-chosen.png`).
- Policy groups in the route menu (#311): `route_groups` in `GET /v1/status`
  lists the fixture's own group, a site rule naming it reads as
  `group:<name>` and its button shows the group; the menu lists groups
  before lines, its search (focused on opening) matches line names and
  subscription names, the subscription is shown beside each line, and an
  app picked onto the group sends `group:<name>` (`route-menu-groups.png`).
- Service checks on the Policy groups page (#316): the fixture's results show
  as tags on a group's members, **Check services** sits beside **Test
  speed**, its hover counts the group's lines, and it asks for exactly those
  lines; no sideways scroll at 860 and 1100 px (`policies-check-services.png`).
- The enhanced mode switch where the Linker Helper is not running and this
  Linker cannot install it (Linux CI): Settings shows the command that
  starts it, the switch cannot turn on, and Home points to Settings. (Where
  the app can install it but fails, a message says why and the switch
  settles off.)
- The dot on Subscriptions (on Advanced while folded): data running low,
  expiring soon, three failed updates in a row, each with its reason, gone
  with the problem; deleting a subscription asks first and Undo adds it back,
  or says why not while its address is down (`subscription-*.png`).
- Undo after switching a line, and that it leaves a newer choice alone
  (`line-switch-undo.png`).
- Search in Settings by Ctrl+F: names, other words for them, the folded
  section, nothing found (`settings-search-*.png`).
- Checkboxes, radio buttons and drop-downs are drawn by the app, not the
  system: the group editor in light and dark at both widths, by label click,
  Space and focus ring (`group-editor-<theme>-<width>.png`, always kept).
- The AI assistant against a stand-in model on a local port (OpenAI-compatible,
  so no key): the setup card until a model is set; in light and dark at both
  widths a question gives a tool step, a reply and a proposal card that
  changes no rule until applied, with a pasted key kept on this computer;
  once: Apply adds the rule, Undo removes it, History lists the chat without
  the key, and the settings open and close. With `UI_SMOKE_WEB=1` the page
  says the assistant is off on the router's web page. `assistant-setup-*.png`,
  `assistant-proposal-*.png` and `assistant-applied-*.png` are always kept.

Output: one `PASS`/`FAIL` line per check and `RESULT pass=N fail=M`; exit
code 1 on any failure, 2 when it cannot start. `UI_SMOKE_DIR` gets
`screenshots/` (failures only, or every page with `UI_SMOKE_SHOTS=all`),
`log.json` (each check, console errors and warnings) and `daemon.log`. CI
runs it in the `ui-smoke` job and uploads them when it fails.

Environment: `LINKER_BIN` (default `bin/linker`), `UI_SMOKE_DIR`,
`UI_SMOKE_SHOTS=all`, `UI_SMOKE_DIST` (another built UI, e.g. to check that
the test catches a broken one).
