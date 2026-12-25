# Windows Preview checklist: notifications, temporary rules, modules, links

One pass on Windows with **Linker Preview**, for what has only been tested in
CI and headless Chromium so far:

- notifications (LNK-48)
- temporary rules (LNK-49)
- `linker-preview://` links (LNK-50)
- modules and backups with modules (LNK-52)

The Windows machine is short of memory, so:

- Only one Linker Preview process runs: no enhanced mode, no system proxy and
  no second browser window.
- Parts the macOS run covers that do not differ on Windows are marked
  *optional*.
- The run takes about 30 minutes, or 40 with the optional parts.

The official Linker, its data (`%APPDATA%\linker`), its `linker://` link
registration, its port and the system proxy are never touched.

## Report

For each step, write **pass**, **fail** (with what happened) or **skipped**
(with why).

Screenshots:

- Name them `win-<step>-<what>.png`.
- Share them in the myco thread, not in the repository.
- Crop to the window; for a toast, take the toast itself.

Also write down the Preview process's memory (Task Manager → Details →
`Linker-Preview.exe`) at steps 1f and 9b.

## 1. Prepare (5 min)

Build on the Mac or Linux machine, from latest `main`; copy the two files to
the Windows machine, for example to `C:\linker-check\`.

| | Do | Expect |
| --- | --- | --- |
| 1a | `make windows-app FLAVOR=preview VERSION=v0.0.0-check` and `make cross CROSS_TARGETS=windows/amd64 FLAVOR=preview VERSION=v0.0.0-check`. Copy `bin/Linker-Preview.exe`, and `bin/linker-windows-amd64.exe` renamed to `linker-preview.exe`. Write down the commit. | Both files built |
| 1b | In PowerShell, take snapshots of the official app's state: `Get-FileHash $env:APPDATA\linker\profile.yaml > C:\linker-check\before.txt; reg query "HKCU\Software\Classes\linker\shell\open\command" >> C:\linker-check\before.txt; reg query "HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings" /v ProxyServer >> C:\linker-check\before.txt` (skip the lines whose key does not exist). | The file exists |
| 1c | If `%APPDATA%\linker-preview` exists, rename it to `linker-preview.before-check`. | — |
| 1d | Create `%APPDATA%\linker-preview\profile.yaml` with the profile under [Fixtures](#fixtures). Use the official app's proxy port for the `Official` node (Settings → Proxy port in the official app). | — |
| 1e | Let `linker-preview://` links reach Preview, for this user only (Preview does not register links itself; the official `linker://` key is not touched): `reg add HKCU\Software\Classes\linker-preview /ve /d "URL:Linker Preview" /f`, `reg add HKCU\Software\Classes\linker-preview /v "URL Protocol" /d "" /f`, `reg add HKCU\Software\Classes\linker-preview\shell\open\command /ve /d "\"C:\linker-check\Linker-Preview.exe\" \"%1\"" /f` | Three "The operation completed successfully." |
| 1f | Turn Windows **Do not disturb** (Focus assist) off. Start `C:\linker-check\Linker-Preview.exe`. | The window opens on Home, "Connected". The tray has a Linker Preview icon. |
| 1g | `cd C:\linker-check; .\linker-preview.exe status` | `core running`, `mode rule · proxy 127.0.0.1:27896` |

Screenshot: `win-01-home.png`.

## 2. Notification switches (1 min)

| | Do | Expect |
| --- | --- | --- |
| 2a | Settings → Notifications; turn **Temporary rules** on. | Module updates is on by default. Windows does not ask for permission. |

Screenshot: `win-02a-switches.png`, in Chinese and in English.

## 3. Start two temporary rules (2 min)

| | Do | Expect |
| --- | --- | --- |
| 3a | `.\linker-preview.exe site route --domain example.com --via direct --for 3m` | Ends in 3 minutes |
| 3b | `.\linker-preview.exe rule add --rule IP-CIDR,203.0.113.0/24,DIRECT,no-resolve --ttl 4m` | Ends in 4 minutes |
| 3c | Open Rules. | The Temporary rules section lists both, with end times and time left. |
| 3d | Minimize the Preview window. | — |

Screenshot: `win-03c-temporary.png`.

## 4. Links (6 min, while the rules run)

Run each `start` line in **cmd** (not PowerShell). Open them from cmd, which
stays in front.

| | Do | Expect |
| --- | --- | --- |
| 4a | `start "" "linker-preview://open?page=rules"` | The window comes up on Rules, no dialog. Task Manager shows **one** `Linker-Preview.exe`: the second start handed the link over and exited. |
| 4b | `start "" "linker-preview://mode/global"`; press Esc. | **Allow this link?** "Switch Linker to Global mode". Esc cancels: mode stays Rule. |
| 4c | Same link; tick **Don't ask again for mode changes**; Allow. Then `start "" "linker-preview://mode/rule"`. | Global, then Rule with no dialog. |
| 4d | Settings → **Links that run without asking** → **Ask again**. | "None: every link asks first." |
| 4e | `start "" "linker-preview://route?site=chat.openai.com&via=direct&for=1h"`; Allow. | The dialog shows the end time (now + 1 hour); Rules lists the temporary rule. |
| 4f | `start "" "linker-preview://mode/nonsense"` | Only brings the window up. |
| 4g | `reg query "HKCU\Software\Classes\linker\shell\open\command"` | Unchanged from 1b (still the official app, or absent as before) |

Screenshots: `win-04b-dialog.png`, `win-04e-route-dialog.png` (in Chinese and
in English).

## 5. Temporary rules end (by 4 min after step 3)

Keep Preview minimized until both toasts came.

| | Do | Expect |
| --- | --- | --- |
| 5a | Wait for the site rule's end. | A Windows toast from Linker Preview: **Temporary rule ended**, "example.com goes the usual way again." |
| 5b | Wait for the IP rule's end. | A second toast, about `IP-CIDR,203.0.113.0/24` |
| 5c | Click the second toast (or find it in the notification center). | Preview opens on Rules. Only the chat.openai.com rule is left. |
| 5d | With Preview in front: `.\linker-preview.exe site route --domain example.org --via direct --for 1m`; wait. | When it ends, an in-window message shows, not a toast. |

Screenshots: `win-05a-toast.png`, `win-05d-in-window.png`.

## 6. Modules: pasted (5 min)

| | Do | Expect |
| --- | --- | --- |
| 6a | Rules → Modules → **Add module** → **Paste text**; paste the sgmodule under [Fixtures](#fixtures); **Preview**. | Acceptance Ads: 4 rules, 1 host, 1 DNS server. It decides example.net instead of your route. Skipped: [General], the USER-AGENT line, [MITM], [Script] and [URL Rewrite], with reasons. Nothing added yet. |
| 6b | **Add and turn on**; then `.\linker-preview.exe route explain --host www.example.net` | Added; `layer: module:Acceptance Ads`, REJECT |
| 6c | `curl.exe -sS -x http://127.0.0.1:27896 -m 5 -o NUL -w "%{http_code}" https://example.net/` | Fails at once (connection reset), `000` |
| 6d | Sites. | example.net shows **Decided by module Acceptance Ads**. |
| 6e | Switch the module off, then on. | Explain falls back to `DOMAIN-SUFFIX,example.net,DIRECT` while off; the badge goes and comes back. |

Screenshots: `win-06a-preview.png` (light and dark), `win-06d-badge.png`.

## 7. Optional: from an address, with an update (8 min)

The same as macOS step 7 (a secret gist as the address; edit it; `module
update`; one toast **Module update**; apply from the Update dialog). Do it
here only if the macOS run could not, or to see the Windows toast.

## 8. Optional: backups with modules (3 min)

The same as macOS step 8. The format is the same on every system; skip it
when the macOS run passed.

## 9. Restart (3 min)

| | Do | Expect |
| --- | --- | --- |
| 9a | Tray icon → Quit; start `Linker-Preview.exe` again. | — |
| 9b | Rules; Settings → Notifications. Write down the memory. | The chat.openai.com temporary rule keeps its end; the module is there and on; Temporary rules notifications still on. |

Screenshot: `win-09b-after-restart.png`.

## 10. Clean up and compare (3 min)

| | Do | Expect |
| --- | --- | --- |
| 10a | Quit Preview. `reg delete HKCU\Software\Classes\linker-preview /f`. Delete `%APPDATA%\linker-preview`; if 1c renamed a folder, rename it back. | — |
| 10b | Run the commands of 1b again into `after.txt`; `fc C:\linker-check\before.txt C:\linker-check\after.txt` | "no differences encountered" |
| 10c | Delete `C:\linker-check`. | — |

## Fixtures

The test profile and the pasted module are the same as in the
[macOS checklist](macos-preview-checklist-notify-temp-modules-links.md#fixtures).
Replace the `Official` node's port with the official Windows app's port.
