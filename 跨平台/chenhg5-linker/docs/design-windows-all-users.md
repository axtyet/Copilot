# Design: a Windows install for all users

Status: agreed (review on #525). Built: install, uninstall, updates, going back, and two people at once.

Linker for Windows installs itself for one person: `Linker.exe` copies itself
to `%LOCALAPPDATA%\Programs\Linker` on first start (`internal/wininstall`),
with a Start menu shortcut and an "Apps & features" entry under HKCU, and
updates replace that copy without administrator rights. This stays the
default. Shared computers (a family PC, a lab, a small office) want one copy
in `C:\Program Files\Linker` that every account can start, as other
programs do.

## Choosing it

- **Settings › General › "Install for everyone on this computer"**, with
  the Windows shield: it asks for administrator rights (UAC), installs, then
  restarts Linker from the new place. It is shown only on Windows, and only
  while Linker runs from a per-user install.
- **`Linker.exe --install-all-users`**, for administrators and deployment
  tools (Intune, Group Policy scripts). Run from an elevated prompt it asks
  nothing; otherwise it asks for elevation once. `--dry-run` prints what it
  would do. It sits beside the existing `--install-helper` and
  `--uninstall`.
- **First start is unchanged**: a downloaded `Linker.exe` still installs
  for the person running it, without a question. Asking everyone on first
  start would slow down the common case for the few who share a computer.
- **No `linker` CLI command for now.** The `linker app ...` commands are
  about apps that use the network (`app list`, `app route`), so
  `linker app install` would read as "route an app". The CLI is a separate
  program that cannot install the app it does not contain; it can point to
  `Linker.exe --install-all-users` in its help.

## Where things go

| What | Per user (today, unchanged) | All users |
|---|---|---|
| Program | `%LOCALAPPDATA%\Programs\Linker\Linker.exe` | `C:\Program Files\Linker\Linker.exe` |
| Install record, kept previous version | `%APPDATA%\linker\updates` | `%ProgramData%\Linker\App` (administrators write, users read) |
| Start menu | the person's Start menu | the common Start menu (`%ProgramData%\...\Start Menu\Programs`) |
| "Apps & features" entry | HKCU | HKLM |
| Settings, profile, subscriptions, secrets, logs | `%APPDATA%\linker` | the same: each person keeps their own |
| Login item | HKCU Run | HKCU Run: each person turns it on or off for themselves |
| `linker` CLI | `~\.local\bin\linker.exe` | the same, per person |

The Linker Helper (enhanced mode) already installs its service program in
`C:\Program Files\Linker`. The app goes in the same folder. Each removes
only its own files, and the folder goes when it is empty.

### Folder permissions

The install creates its folders admin-only, with explicit permissions that
inherit nothing from the folder above, the same ones the Helper uses, so it
does not matter which is installed first:

- `C:\Program Files\Linker` and `%ProgramData%\Linker\App` (with its
  `staging` and `previous.noindex`): SYSTEM and Administrators full
  control, Users read and run.
- `%ProgramData%\Linker`: SYSTEM and Administrators only, as the Helper
  requires. Everyone can still open a file below it by its full path.

A folder that is already there is used only when its owner is
Administrators, SYSTEM or TrustedInstaller and nobody else can change it.
Otherwise the install stops and names the folder, so an administrator can
remove it. It never takes over a folder Linker did not create. The install
holds each folder open while it works, and refuses links (reparse points)
on the way.

Nothing per person is written to Program Files or ProgramData: a second
account that starts Linker gets its own `%APPDATA%\linker` as today.

Autostart stays per person rather than HKLM Run. HKLM Run would start
Linker, with a tray icon, for every account, including people who never
use it.

## Elevation

The non-elevated app starts the elevated part with `ShellExecuteEx`
("runas") and the person's SID. It waits for a ready file, as updates do
today (#242). A dismissed UAC prompt changes nothing: the existing
`elevation.ErrCancelled` reports it.

The elevated part only does machine-wide work:
- creates the folders as above and copies the program in;
- writes the HKLM entry and the common shortcut.

It reports back only through its exit code. It never starts Linker itself,
which would run the app with administrator rights or as the wrong account.
The person's Linker waits for that exit code, then restarts itself from the
new place, or shows the error.

The person's own part runs back in their normal process: their login item
and their old per-user copy. A standard user needs an administrator's
password at the prompt, as for any program install.

## Updates: a UAC prompt once per update

**Choice: the all-users program is replaced by an elevated step that asks
once per update. There is no scheduled task or service.**

1. Each person's Linker finds and downloads the update into their own
   `%APPDATA%\linker\updates`, and checks it against `SHA256SUMS`, as today.
   It also makes the pre-update profile backup, as today.
2. "Install update" shows the shield. Linker starts the **installed**
   `C:\Program Files\Linker\Linker.exe` elevated with
   `--apply-update <file> --version <v>`. That program is trusted, because
   only administrators can write its folder. The downloaded file is not
   elevated, so it never runs with administrator rights.
3. The elevated step trusts nothing it is handed. It reads the file into its
   own `%ProgramData%\Linker\App\staging`, fetches `SHA256SUMS` for that
   version itself over HTTPS, and checks the staged copy, which is the file
   it installs. It refuses a version that is not newer than the installed
   one.
4. It swaps the program (`swapExe`, which puts the old one back on
   failure). Windows lets a running program be renamed, so this works while
   Linker runs. It keeps the previous copy (see below) and exits with a
   code that says how it went.
5. The person's Linker, which waited for that code, restarts itself from
   the new program, unelevated, or shows the error.

Other people signed in at the same time keep running the old copy: Windows
lets a running program be renamed. Their Linker sees that the installed
version is newer than the one running and says "Restart Linker to use
version X". It does not download the update again.

A standard user who cannot approve the prompt sees "An administrator needs
to approve this update". Automatic checks and downloads go on. Installing
never happens silently.

Why not a scheduled task or service running as SYSTEM:
- **Security:** it would let any account have a SYSTEM process replace a
  program in Program Files. Windows builds are not code-signed, so the
  SYSTEM side would trust a file because a standard user handed it over
  plus a checksum from the same release. A bug there would become a local
  privilege escalation.
- **Control:** administrators of shared computers usually want to approve
  what gets installed.
- **More parts:** registering the task, updating the task itself,
  removing it.

We can revisit this once Windows builds are code-signed. Then the Helper
service, already LocalSystem when installed, could check the signature
and apply updates without a prompt.

## Going back to the previous version (#510, #521)

- **Where the copy goes:** the copy kept before an update goes to
  `%ProgramData%\Linker\App\previous.noindex\Linker.exe`, with
  `previous.json` beside it. The elevated step writes both, so every
  account's Linker can read them and show the Settings row.
  `previous.json` records the copy's SHA-256, as today.
- **Going back:** this needs elevation, like an update. The elevated step
  runs with `--rollback` and takes no file from the caller: it uses the
  copy it kept and checks it against the SHA-256 in `previous.json`. That
  file is reliable because only administrators can write it. Going back is
  the one case where an older version may be installed.
- **The profile check stays per person:**
  - The person who installed the update has a backup from before it, and
    is asked about their profile as today.
  - Other people have no such backup, so their profile is kept. Profile
    keys an older version does not know are kept since #509.
- **Channels stay a per-person setting:**
  - Whoever approves an update installs the version their channel offers.
  - A person on the stable channel is never offered an older version than
    the one installed, only going back.
  - Dismissing an update is per person.

## Uninstalling

"Apps & features" runs `Linker.exe --uninstall`. Run from the all-users
program, it does the person's own part first: their Linker quits, and
their system proxy, login item and CLI shim go. Then it asks for elevation
for the rest.

- **Removed:**
  - the program in `C:\Program Files\Linker`;
  - the common shortcut and the HKLM entry;
  - `%ProgramData%\Linker\App`;
  - the app block's filters, as a per-user uninstall already removes them.
- **Kept:** everyone's data folder, as today, and the Linker Helper's
  service and files: another account's Linker may still use it.
  `--uninstall-helper` removes it.
- **Other signed-in people:** if they still run Linker (all-users, or a
  per-user one that has not moved yet), the uninstall
  stops and asks for Linker to be quit first. A clean quit turns off that
  person's system proxy. A Linker that is simply ended would leave their
  proxy pointing at a closed port.
- **Other accounts' login items and CLI copies:** they stay. Windows skips
  a login item whose program is gone, and each person's CLI is their own.

## Moving from a per-user install

- **The person who installs for all users:**
  - Once the elevated step succeeds, their own Linker removes its per-user
    copy, its HKCU entry and its Start menu shortcut.
  - It points their login item at the new program and starts it.
  - Their data folder stays where it is.
- **Other accounts with their own per-user install:**
  - The next time they start Linker, the per-user Linker sees the
    all-users install and moves itself the same way. No administrator is
    needed, since only their own files change.
  - If their per-user copy was newer, they are offered the update to that
    version through the prompt above.
- **Starting from Program Files:** a Linker started from Program Files
  never copies itself back to `%LOCALAPPDATA%`. Today's `EnsureInstalled`
  would, so it learns the second layout.
- **Going back to per user:** uninstall for all users, then start a
  downloaded `Linker.exe`.

## Two people signed in at once

- **One Linker each:** this already works. The single-instance lock is per
  sign-in session.
- **Control port (`9097`):** it already moves to a free port when it is
  taken. Each person's `daemon.json` holds their own address and token,
  and other accounts cannot read it.
- **Proxy port (`7890`, in the profile):** today the second person's Linker
  fails to start, saying another program has the port. This already
  happens with two per-user installs.
  - A profile created on first start picks the next free port when
    7890 is taken (this was already so). Existing profiles are not
    changed.
- **The proxy port is open to every account on the computer:** it listens
  on `127.0.0.1`, so another account could use someone else's lines. This
  is not new, and the docs will say so. Locking the port to one
  account needs proxy authentication, which the Windows system proxy
  cannot send. That is left for later.
- **System proxy:** it is a per-person setting (HKCU), so each person's
  points at their own Linker.
- **Enhanced mode (TUN):** routes are system-wide, so only one person can
  have it on at a time.
  - **How each person gets it:** with the Helper, which belongs to the one
    account it was installed for, or by running Linker elevated, which
    needs an administrator.
  - **Second person:** if a second person turns it on while another
    session has it on, they get a clear "enhanced mode is on for another
    account on this computer" instead of a failed start.
    - **How:** the process that runs enhanced mode (an elevated Linker
      or the Helper) creates a computer-wide named object, readable only
      by SYSTEM and Administrators and made only by Linker's elevated
      parts, in the same step that checks for it,
      and keeps it while any of its enhanced-mode cores runs. A start
      that finds it, or may not open it, is refused with
      `tun.other_account` before the adapter or routes change. Windows
      drops it when that process ends. Reloads in the same process keep
      it. Where it cannot be made, enhanced mode works as before,
      without the check.
    - **The Helper** serves the account that installed it; installing it
      for another account is refused while enhanced mode is on.
  - **Out of scope:** running it for several people at once.

## Building it

In three pull requests, each usable on its own:

1. **Install and uninstall** (`internal/wininstall`, the app):
   - the all-users layout: paths from Program Files, ProgramData and the
     common Start menu, with test-supplied folders;
   - telling which install the running program belongs to, and what a
     per-user Linker does when an all-users install exists;
   - creating and checking the admin-only folders;
   - `--install-all-users`, `--uninstall --all-users`, moving across, and
     the Settings entry;
   - unit tests on every system for the decisions and paths; Windows tests
     in temporary folders and a test registry key, including a folder that
     is already there and that users can change; a Windows CI job that
     installs for all users, starts Linker and uninstalls (GitHub's Windows
     runners run elevated);
   - docs: `README.md` and `docs/windows-build.md`.
2. **Updates and going back** (`internal/update`, the daemon, the app):
   - `--apply-update` and `--rollback`: staging, its own `SHA256SUMS`
     check, refusing older versions, the swap, and the previous copy in
     ProgramData;
   - the app waiting for the exit code and restarting itself;
   - the update row's shield, "an administrator needs to approve" and
     "restart to use version X";
   - CI: update from a local file with test sums, then go back.
3. **Two people at once**: a new profile's free proxy port, and the
   "enhanced mode is on for another account" message.

A test on a real laptop with a real UAC prompt comes after that, and only
once you agree.

Settled in review: a Settings entry plus `--install-all-users` is enough,
with no question on first start; and one UAC prompt per update is fine, with
no SYSTEM updater while Windows builds are unsigned.
