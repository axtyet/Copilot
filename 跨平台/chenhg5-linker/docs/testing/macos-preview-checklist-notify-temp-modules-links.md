# macOS Preview checklist: notifications, temporary rules, modules, links

One pass on a Mac with **Linker Preview**, for what has only been tested in
CI and headless Chromium so far:

- notifications (LNK-48)
- temporary rules (LNK-49)
- `linker-preview://` links (LNK-50)
- modules and backups with modules (LNK-52)

The steps are ordered so the whole run takes about 45 minutes with one
Preview window, no enhanced mode and no system proxy. Timed parts (rules
that end in a few minutes, links that expire) overlap with other steps.

The official Linker.app, its profile (`~/Library/Application Support/linker`),
its port and the system proxy are never touched. If a step would need them,
skip it and say so in the report.

## Report

For each step, write **pass**, **fail** (with what happened) or **skipped**
(with why).

Screenshots:

- Name them `mac-<step>-<what>.png`, for example `mac-04c-route-dialog.png`.
- Take them in the app's language as you use it. Steps that ask for both
  languages say so.
- Share them in the myco thread, not in the repository: they can show local
  network details.
- Crop to the window; a system notification needs the notification itself.

## 1. Prepare (5 min)

| | Do | Expect |
| --- | --- | --- |
| 1a | On the Mac, build from latest `main`: `make preview-app`. Write down the commit (`git rev-parse --short HEAD`). | `built bin/Linker Preview.app` |
| 1b | Take snapshots of the official app's state: `shasum ~/Library/Application\ Support/linker/profile.yaml > /tmp/lnk-before.txt; scutil --proxy >> /tmp/lnk-before.txt` | The file exists |
| 1c | If Preview is running, quit it. Move its data aside: `mv ~/Library/Application\ Support/linker-preview ~/Library/Application\ Support/linker-preview.before-check` (skip if it does not exist). | No `linker-preview` folder left |
| 1d | Create `~/Library/Application Support/linker-preview/profile.yaml` (mode 0600) with the profile under [Fixtures](#fixtures). Use the official app's proxy port as the `Official` node's port (10808 on this Mac). | — |
| 1e | `open "bin/Linker Preview.app"` | The window opens on Home and shows "Connected". No notification permission prompt at launch. |
| 1f | `~/.local/bin/linker-preview status` | `core running`, `mode rule · proxy 127.0.0.1:27896` |

Screenshot: `mac-01-home.png` (Home after launch).

## 2. Notification switches (2 min)

| | Do | Expect |
| --- | --- | --- |
| 2a | Settings → Notifications. | Subscription plans, Enhanced mode problems, New versions and **Module updates** are on; Line failovers, Network policies and **Temporary rules** are off. |
| 2b | Turn **Temporary rules** on. | macOS asks whether "Linker Preview" may send notifications (the first time on this Mac). Choose Allow. The switch stays on. |
| 2c | `linker-preview notification list` | `temporary on`, `modules on` |

Screenshots:

- `mac-02a-switches.png`: the switches, in Chinese and in English.
- `mac-02b-permission.png`: the macOS permission prompt.

## 3. Start two temporary rules (2 min)

These end during step 4.

| | Do | Expect |
| --- | --- | --- |
| 3a | `linker-preview site route --domain example.com --via direct --for 3m` | `example.com goes through DIRECT until <time>` |
| 3b | `linker-preview rule add --rule IP-CIDR,203.0.113.0/24,DIRECT,no-resolve --ttl 4m` | A temporary rule ending in 4 minutes |
| 3c | Open Rules. | A **Temporary rules** section lists both, each with what it does, its end time and the time left. The IP rule adds "When it ends, Linker reloads, so open connections restart." |
| 3d | `linker-preview route explain --host www.example.com` | `layer` is the site rule's id and the policy is the temporary rule's |
| 3e | Switch to another app (Finder), so Preview's window is not in front. | — |

Screenshot: `mac-03c-temporary.png`.

## 4. Links (8 min, while the rules run)

Use `open "<link>"` in Terminal (Terminal stays in front; Preview comes up for
links). Write down the time of 4a.

| | Do | Expect |
| --- | --- | --- |
| 4a | `open "linker-preview://mode/global"`, then do nothing for 2 minutes. | The window comes up with **Allow this link?** and "Switch Linker to Global mode". After 2 minutes the dialog is gone and the mode is still Rule. |
| 4b | `open "linker-preview://open?page=rules"` | The window shows Rules. No dialog. |
| 4c | `open "linker-preview://mode/global"`, then press Esc. | The dialog closes; the mode stays Rule. Enter on the dialog does not allow. |
| 4d | Same link; click **Allow**. | Mode is Global (Home and `linker-preview status`). |
| 4e | `open "linker-preview://mode/rule"`; tick **Don't ask again for mode changes**; Allow. Then `open "linker-preview://mode/direct"`. | First: dialog, mode Rule. Second: no dialog, mode Direct. |
| 4f | Settings → **Links that run without asking**. | "Mode changes" is listed. Click **Ask again**: the list says "None: every link asks first." |
| 4g | `open "linker-preview://mode/rule"`, Allow. | The dialog shows again (the remembered choice is gone); mode Rule. |
| 4h | `open "linker-preview://route?site=chat.openai.com&via=direct&for=1h"` | The dialog says "Send chat.openai.com through a direct connection until <now + 1 hour>". Allow: Rules → Temporary rules lists it. |
| 4i | `open "linker-preview://mode/nonsense"` and `open "linker-preview://route?site=x.example&via=reject&for=1h"` | Each only brings the window up: no dialog, nothing changes. |
| 4j | `plutil -p "bin/Linker Preview.app/Contents/Info.plist" \| grep -A3 CFBundleURLSchemes` | Only `linker-preview`. Do not open `linker://` links during this run: they belong to the official app. |

Screenshots:

- `mac-04a-mode-dialog.png`
- `mac-04e-remember.png`: the dialog with the box ticked.
- `mac-04f-settings-links.png`: before and after **Ask again**.
- `mac-04h-route-dialog.png`: in Chinese and in English.

## 5. Temporary rules end (by 4 min after step 3)

Keep Preview's window behind another app until both notifications came.

| | Do | Expect |
| --- | --- | --- |
| 5a | Wait for the site rule's end (3 min after 3a). | A macOS notification **Temporary rule ended**: "example.com goes the usual way again." It comes within a few seconds of the end. |
| 5b | Wait for the IP rule's end (4 min after 3b). | A second notification, about `IP-CIDR,203.0.113.0/24`. (Before the fix in this change, a second rule ending within the hour was not notified.) |
| 5c | Click the second notification. | Preview comes to the front on Rules. The Temporary rules section shows only the link's chat.openai.com rule. |
| 5d | `linker-preview events --limit 30` | Two `temporary rule for … ended` lines. The site rule's says it went back to its line and closed only its connections (no reload); the IP rule's end reloaded the core. |
| 5e | With Preview in front: `linker-preview site route --domain example.org --via direct --for 1m`; wait. | When it ends, an in-window message shows in the corner instead of a macOS notification. |

Screenshots:

- `mac-05a-notification.png`: the macOS notification.
- `mac-05e-toast.png`: the message in the window.

## 6. Modules: pasted (6 min)

| | Do | Expect |
| --- | --- | --- |
| 6a | Rules → Modules → **Add module** → **Paste text**; paste the sgmodule under [Fixtures](#fixtures); **Preview**. | Name Acceptance Ads, 4 rules, 1 host, 1 DNS server. "Routes" lists example.net, example.org, \*ads.example\*, linker-check.invalid. "Decides these instead of your own routes": example.net. **Skipped** lists [General] dns-server, [Rule] the USER-AGENT line, [MITM], [Script] and [URL Rewrite], each with a reason. Nothing is added yet (`linker-preview module list` says no modules). |
| 6b | **Add and turn on**. | A message says the module was added (4 rules). The Modules section lists it, on, "pasted". |
| 6c | `linker-preview route explain --host www.example.net` | `layer: module:Acceptance Ads`, policy REJECT |
| 6d | `curl -sS -x http://127.0.0.1:27896 -m 5 -o /dev/null -w '%{http_code}\n' https://example.net/` | Fails at once: `Connection reset by peer`, code `000`. |
| 6e | Start `python3 -m http.server 8765 --bind 127.0.0.1` in another Terminal tab, then run `curl -sS -x http://127.0.0.1:27896 http://linker-check.invalid:8765/ -o /dev/null -w '%{http_code}\n'`. Stop the server afterwards. | `200`: the module's DIRECT rule and hosts entry sent the name to 127.0.0.1. |
| 6f | Sites. | My sites → example.net shows **Decided by module Acceptance Ads**. |
| 6g | Rules → expand the module. | Its rules as used; `DOMAIN-SUFFIX,example.org,PROXY` shows as `…,Proxy`. |
| 6h | Turn the module's switch off. Repeat 6c and look at Sites. | Explain matches the person's rule `DOMAIN-SUFFIX,example.net,DIRECT`; the badge is gone. Turn it back on. |

Screenshots:

- `mac-06a-preview.png`: in Chinese and in English, light and dark.
- `mac-06b-section.png`: the Modules section.
- `mac-06f-badge.png`: the Sites badge.

## 7. Modules: from an address, with an update (8 min)

This needs an https address whose content you can change. Use a secret GitHub
gist holding the second sgmodule under [Fixtures](#fixtures), and its **Raw**
address without the revision part:
`https://gist.githubusercontent.com/<user>/<id>/raw/acceptance.sgmodule`.
GitHub may serve the old content for up to 5 minutes after an edit. Without
a gist, skip this step.

| | Do | Expect |
| --- | --- | --- |
| 7a | Add module → From an address → the Raw address → Preview → **Add and turn on**. | Added. The list shows the address as `https://gist.githubusercontent.com/…` only. |
| 7b | `linker-preview module update --name "Acceptance Remote"` | `no newer version` |
| 7c | Edit the gist: replace `DOMAIN-SUFFIX,two.example,DIRECT` with `DOMAIN-SUFFIX,three.example,REJECT`. Switch to another app. Wait about 5 minutes, then run 7b again (repeat until it shows a change). | It shows `+ DOMAIN-SUFFIX,three.example,REJECT` and `- DOMAIN-SUFFIX,two.example,DIRECT`. A macOS notification **Module update**: "Acceptance Remote has a newer version…". |
| 7d | Run 7b once more. | The same change shows; no second notification. |
| 7e | `linker-preview route explain --host two.example` | Still the module's DIRECT rule: the new version is not used yet. |
| 7f | Click the notification (or open Rules). The module shows **Update**; click it. | The dialog lists the rule added and removed. Click **Use the new version**. |
| 7g | `linker-preview route explain --host three.example` | `layer: module:Acceptance Remote`, REJECT |
| 7h | `linker-preview events --limit 40 \| grep -i gist` | No output: the address is not in the event log. |

Screenshots:

- `mac-07c-notification.png`
- `mac-07f-update.png`: the update dialog, in Chinese and in English.

## 8. Backups with modules (4 min)

| | Do | Expect |
| --- | --- | --- |
| 8a | Backup & restore → leave the credentials box unticked → Download backup. | A file is saved. `grep -c gist <file>` prints `0`. `grep -c '"kind": "module"' <file>` prints `1` (or `0` if step 7 was skipped). |
| 8b | `linker-preview module remove --name "Acceptance Ads"` | Removed |
| 8c | Choose backup file → the file from 8a. | The preview lists **Modules · Acceptance Ads** as added. It shows no address. |
| 8d | Confirm and apply. | Both modules are back, Acceptance Ads first and on. Acceptance Remote still has its address. |

Screenshot: `mac-08c-restore.png`.

## 9. Restart (3 min)

| | Do | Expect |
| --- | --- | --- |
| 9a | Quit Preview (menu bar icon → Quit) and open it again. | — |
| 9b | Rules. | The chat.openai.com temporary rule from 4h is still there with its original end. Both modules are there, in the same order and state. |
| 9c | Settings → Notifications. | Temporary rules still on. Launch did not show a permission prompt. |

Screenshot: `mac-09b-after-restart.png`.

## 10. Clean up and compare (3 min)

| | Do | Expect |
| --- | --- | --- |
| 10a | Quit Preview. Delete the test data: `rm -rf ~/Library/Application\ Support/linker-preview`. If 1c moved a folder aside, move it back. | — |
| 10b | `shasum ~/Library/Application\ Support/linker/profile.yaml; scutil --proxy`; compare with `/tmp/lnk-before.txt`. | Identical |
| 10c | Delete the gist from step 7. | — |

## Fixtures

Test profile (`profile.yaml`; replace `10808` with the official app's port):

```yaml
mode: rule
listen: 127.0.0.1:27896
proxies:
  - {name: Official, type: socks, server: 127.0.0.1, port: 10808}
groups:
  - {name: Proxy, type: select, proxies: [Official, DIRECT]}
rules:
  - DOMAIN-SUFFIX,example.net,DIRECT
  - MATCH,Proxy
```

Pasted module (step 6):

```ini
#!name=Acceptance Ads
#!desc=Made-up module for the acceptance run
[General]
dns-server = 1.1.1.1
[Rule]
DOMAIN-SUFFIX,example.net,REJECT
DOMAIN-SUFFIX,example.org,PROXY
DOMAIN-KEYWORD,ads.example,REJECT-TINYGIF
DOMAIN-SUFFIX,linker-check.invalid,DIRECT
USER-AGENT,Acceptance*,REJECT
[Host]
linker-check.invalid = 127.0.0.1
*.corp.invalid = server:1.1.1.1
[MITM]
hostname = %APPEND% *.example.net
[Script]
x = type=cron,cronexp="0 * * * *",script-path=https://example.invalid/x.js
[URL Rewrite]
^https://example\.net/ad - reject
```

Remote module (step 7, the gist's content):

```ini
#!name=Acceptance Remote
[Rule]
DOMAIN-SUFFIX,one.example,REJECT
DOMAIN-SUFFIX,two.example,DIRECT
```
