# Design: extensions (MasterDnsVPN first)

Status: **proposal**, not agreed. Waiting for the owner's decisions ([§9](#9-decisions-for-the-owner)). Nothing here is built.

**The rule.** A protocol goes into the `linker` binary only if all of these hold:
- pure Go;
- small (about 2 MB or less);
- maintained;
- wanted;
- behind a build tag (DNSTT, Mieru, XHTTP, AmneziaWG).

Everything else becomes a downloadable **extension**. MasterDnsVPN, a DNS tunnel, is meant to be the first: about 62,000 lines of Go, an active upstream, and weak defaults.

**Extensions are not plugins.** The plugins in [design-ai-and-plugins.md](design-ai-and-plugins.md) are declarative packages, or sandboxed scripts, that change Linker's settings and run no native code. An extension is a native program that carries traffic. It is trusted only because we built and signed it, so it never comes from anyone else.

The facts about MasterDnsVPN below come from reading upstream at `f6432df5` (2026-12-25). Nothing was built or run.

## 1. What an extension is

An extension is three things:
- **A signed native program.** Linker downloads it from our own releases.
- **An adapter in Linker.** Small Go code that knows the program's settings, writes its config, and validates the profile fields.
- **A sidecar contract.** The program runs as a child process and offers a local SOCKS5 listener on loopback, with a username and password. The core reaches it through an ordinary `socks` outbound.

Why the adapter stays in Linker:
- Linker must write the program's config and check what the profile says. A program alone can't explain its fields to the UI.
- The adapter is small and pure Go. The protocol code is what is large.
- Fully generic extensions, whose settings are described by a schema in the manifest, can come later if we need them. Not for v1.

## 2. Packaging, signing, verification

**Builds**
- A hand-started workflow, `extensions.yml`, builds each extension from a pinned upstream commit. The commit is kept in `extensions.lock.json`, which is reviewed like any code.
- Build flags: `CGO_ENABLED=0 -trimpath -ldflags "-s -w -buildid="`, with a pinned Go version, so the builds are reproducible.
- Targets: darwin arm64/amd64, windows amd64/arm64, linux amd64/arm64/armv7 (desktop and OpenWrt), linux mipsle softfloat (maybe, for small routers).
- Expected size: about 6–8 MB per binary, from upstream's dependencies (not measured yet).

**Release**
- The release goes in this repository, with tags `ext-<name>-v<upstream>-<n>` (e.g. `ext-masterdnsvpn-v2026.12.25-1`). The release is never marked latest, like `android-v*`.
- The app updater only takes `^v[0-9]` tags, so these tags never look like an app update.
- Assets:
  - one `.tar.gz` (or `.zip` on Windows) per platform, holding the binary, `LICENSE` and `NOTICE`;
  - `manifest.json`;
  - `manifest.json.sig`.

**Manifest**
- Fields: `schema: 1`, `name`, `version`, `serial` (a number that only grows), `upstream` (repository and commit), `license`, `linker_api` (the adapter version it fits), `min_linker`.
- `files`: for each `os/arch`, the file name, size and SHA-256.

**Signature**
- Ed25519 over the exact bytes of `manifest.json`, checked with Go's standard library.
- The public keys are compiled into Linker: one current key and one for rotation.
- The private key is in a GitHub Actions environment secret with a required reviewer (the owner). Only `extensions.yml` from `main` can use it, so a PR or a fork can never sign.
- The existing Sigstore build attestations are added too, so people can check by hand with `gh attestation verify`. Linker itself does not check them: that would need a Sigstore client in the binary.

**What Linker checks before installing, in order**
1. The download URLs come from fixed addresses only:
   - the GitHub API for `chenhg5/linker`, releases with an `ext-` tag;
   - or our own mirror, if one is configured later.
   - Never a URL from a profile, a subscription or a link.
   - Downloads use the existing getter, which falls back to Linker's own proxy where GitHub is blocked.
2. The manifest signature verifies against a compiled-in key.
3. `name` is the one asked for; `serial` is at least the installed one (no rollback); `linker_api` is supported.
4. The size and SHA-256 of the file for this platform match the manifest.
5. The archive is unpacked into a private temp folder (no `..` paths, no links) and moved into place atomically.
6. macOS only: `codesign --verify`. The binary is signed in the workflow with the Developer ID and notarized, using the same secrets as the app.

An offline install (`--file` plus `--manifest`, for routers with no GitHub access) runs checks 2–6 unchanged.

## 3. Where extensions install

| Platform | Install | Folder |
|---|---|---|
| macOS | yes | `~/Library/Application Support/linker/extensions/<name>/<version>/` |
| Windows | yes | `%LOCALAPPDATA%\linker\extensions\...` (per user) |
| Linux desktop | yes | `~/.local/share/linker/extensions/...` (beside the profile) |
| OpenWrt | yes | `/usr/lib/linker/extensions/...`, binary only; the config lives in `/tmp`. Needs about 8 MB of flash, and the LuCI page says so. `/etc/linker` keeps only the record of what is installed, so after a sysupgrade Linker downloads it again. |
| iOS / iPadOS | no | A Network Extension can't start processes, and App Store rule 2.5.2 forbids downloading executable code. |
| Android | no | Since Android 10, apps can't run files they wrote (W^X on app data). Google Play forbids downloading code. The only way is to ship the binary inside the APK as a `lib*.so`, which is "built in" again. If the owner wants it on Android, that would be a separate decision. |

The UI and CLI on phones do this:
- They show MasterDnsVPN lines from a synced profile as "not available on this device", and those lines refuse connections.
- The phones keep DNSTT, which is built in.

Security rules:
- **Extensions always run as the signed-in user, under linkerd.** Never in the Linker Helper, which is root or SYSTEM: it must never run a binary from a folder the user can write to. In enhanced mode the core runs in the Helper and reaches the sidecar over loopback. That is fine.
- **OpenWrt:** linkerd runs as root, so the sidecar is started as `nobody` (Linux credentials on start), in a read-only folder.

## 4. How linkerd runs it

An extension manager in linkerd: a new package, `internal/extension`.

### Front listener and lazy start
- linkerd listens on `127.0.0.1:F`, a SOCKS5 listener with a random username and password per start. The core's `socks` outbound for the line points there.
- On the first connection, linkerd starts the sidecar, waits until it is ready, and relays to it.
- After 2 minutes without connections, it stops the sidecar, as DNSTT closes its tunnel today.
- This matters for MasterDnsVPN in particular. A running client probes resolvers and pings every 15 seconds, which puts load on the resolvers, so an unused line should send nothing.
- The front works the same wherever the core runs (in linkerd or in the Helper).

### The sidecar's DNS queries and Linker's TUN
- In enhanced and router mode, the TUN and the DNS hijack would catch the sidecar's own queries to its resolvers. Per-process rules differ on every OS.
- **The fix is in the config Linker compiles:** one sing-box `direct` inbound on `127.0.0.1:Pk` for each resolver k, with `override_address` set to the resolver. A route rule on those inbound tags, placed before the DNS hijack, sends them to the direct outbound, which already binds to the physical interface.
- The sidecar's resolver list is then `127.0.0.1:P1 … Pn` (MasterDnsVPN accepts `ip:port`). Its own probing and balancing still work for each resolver.
- Its packets never touch the TUN, on every OS, also when the core runs in the Helper.
- The cost is one loopback hop per DNS packet, which is negligible at DNS-tunnel speeds.

### Start
1. Write `config.toml` and `resolvers.txt` (mode 0600) into a private run folder.
2. Start the binary with absolute paths, the run folder as its working directory, and stdin from the null device. Upstream waits for Enter on a config error otherwise.
3. Secrets never go on the command line: no `-k` and no `-json_base64`.
4. Set `GOMEMLIMIT` for the sidecar: 64 MiB on desktop, 32 MiB on routers.

### Ready
The sidecar's listener accepts connections. That is upstream's "Proxy server is listening" moment, which comes only after its MTU tests and session start.
- A first connection waits up to 30 s for it, then fails with a reason ("the tunnel could not start: no resolver answered").
- Upstream closes and reopens its listener on every session reset. The front holds new connections during that time, for up to the same 30 s, so a reset doesn't fail every app at once.

### Stop
- SIGTERM on Unix (upstream shuts down cleanly and tells its server), then a kill after 3 s.
- On Windows, a job object with kill-on-close, so the sidecar never outlives linkerd. A child without a console gets no Ctrl+Break, so Windows always kills it; the server drops the session after 300 s.
- At start, linkerd stops any stale sidecar it finds by pid file and path.

### Crash restart
- Upstream exits 0 even on runtime errors, so any exit counts as a crash.
- Restart with backoff: 1, 2, 4 … up to 60 s. After 5 crashes in 5 minutes, mark the line failed with a reason and stop until the profile changes or someone retries.
- A small upstream PR (about 30 lines) would make runtime errors exit non-zero and skip the Enter prompt without a terminal. Until then we carry it as a patch in the build.

### Logs
- stdout and stderr go into Linker's log as `ext/masterdnsvpn`, through the existing redaction, with `LOG_LEVEL=WARN`.
- At INFO, upstream logs each destination host:port and the DNS names asked for, which we don't want in our logs. It never logs the client key.
- The last 200 lines are kept per extension for `extension logs` and diagnostics.

### Update
- It is checked together with app updates.
- A new version is installed beside the old one and used from the next sidecar start. The previous version is kept for one rollback.
- `linker extension update --dry-run` shows what would change.

### Remove
- Deletes the files and the run folders.
- Lines that use the extension stay in the profile, marked "extension not installed", and refuse connections, as DNSTT lines do in builds without the tag.

## 5. Profile, API, CLI, UI

**Profile**

A line type that names its extension, with the extension's own settings in a block:

```yaml
- name: RU DNS tunnel
  type: masterdnsvpn          # needs the masterdnsvpn extension
  masterdnsvpn:
    domains: [t.example.com]  # delegated (NS) to the tunnel's server
    key: "..."                # secret: masked by the API, mode 0600, left out of backups without credentials
    encryption: aes-256-gcm   # see section 6
    resolvers: [system, 1.1.1.1, 8.8.8.8:53]
    compression: off          # off, zstd, lz4
```

- `server` and `port` are not used: the resolvers carry the traffic.
- The line can be the exit of a chain, or a chain's entry for a Shadowsocks or SSH line through `via` (chains, #564). The latter gives end-to-end encryption on a shared server.

**API**
- `GET /v1/extensions`: available, installed, version, update, status per platform.
- `POST /v1/extensions/{name}/install|update|remove`, each with `dry_run`.
- `GET /v1/extensions/{name}/logs`.

**CLI**
- `linker extension list|show|install|update|remove|logs`, with `--dry-run` on each change, and `--file`/`--manifest` for offline installs.
- Errors have codes such as `extension.not_installed`, `extension.unsupported_platform`, `extension.bad_signature`.
- `linker schema` lists them all.

**UI**
- **Settings, Extensions:** a list with name, size, version, the upstream licence, a link to its source, and Install, Update, Remove and Logs buttons. "Not available on this device" on phones.
- **Add line, MasterDnsVPN form:** if the extension is missing, one Install button (it shows the size), then the form.
- **Lines page:** a line whose sidecar failed shows the reason, as other lines do.
- All of it in five languages, plus the phone strings.

**Docs**
- `docs/extensions.md`: how extensions are trusted and what they can and can't do.
- `docs/profile.md`: the MasterDnsVPN section, with notes on setting up the server.

## 6. MasterDnsVPN: crypto and limits

**Encryption methods** (`DATA_ENCRYPTION_METHOD`)

| Method | What it is | Plan |
|---|---|---|
| 0 | None | Refuse |
| 1 | XOR with the key, zero-padded. **Upstream's default.** | Refuse |
| 2 | ChaCha20 with no MAC | Refuse |
| 3 | AES-128-GCM, key derived with MD5 | Allow, with a warning |
| 4 | AES-192-GCM with the raw key, no KDF | Refuse |
| 5 | AES-256-GCM, key derived with SHA-256 | Our default |

- Only GCM authenticates the server's answers. Upstream's per-packet "checksum" is one byte, not a MAC.
- No replay protection was found beyond ARQ ordering.

**Key and server**
- One key per server, shared by everyone who uses it: no key exchange, no forward secrecy. Anyone holding the key can read everyone's traffic. Say so in the docs, and recommend an SSH or Shadowsocks line `via` the tunnel on a shared server.
- The server logs its key at INFO. Our server notes tell admins to run it at WARN.
- Session and cookie ids are 8 bits each, so a server takes at most 255 sessions.

**Upstream's lack of versioning**
- There is no wire-protocol version, so client and server should be built from the same commit. The manifest records the commit, and our server notes link to the same commit.
- There is no share link. Import would read upstream's TOML or JSON client config, and we would write nothing upstream doesn't read. A `masterdns://` link exists only in another app (qThrone) and is not documented.

**Traffic and memory**
- UDP: SOCKS UDP ASSOCIATE carries port 53 only. A MasterDnsVPN line is TCP only; Linker's UDP rule falls back as it does for other TCP-only lines.
- Memory: each received datagram holds a 64 KiB buffer, and the queue is at least 1024 long, so a backlog could reach 64+ MiB. We set low-memory values (one worker, window 300, 5 active resolvers, a small DNS cache) plus `GOMEMLIMIT`, and measure on a 256 MB router before we say it runs there.

**Settings Linker always writes**
- `SOCKS5_AUTH=true` with random credentials, a fixed port.
- `AUTO_SAVE_RANKED_RESOLVERS=false`, so it doesn't rewrite our file.
- `LOCAL_DNS_ENABLED=false` and `LOCAL_DNS_CACHE_PERSIST_TO_FILE=false`, so it writes no cache file.
- `INTERACTIVE_STATS_ENABLED=false`, `LOG_LEVEL=WARN`.

## 7. Tests (no internet)

**Unit**
- The manifest: bad signature, wrong key, a lower serial, wrong platform, wrong SHA, oversize file, `..` and links in an archive.
- The adapter's config writer, and the profile validation (refused methods).

**Lifecycle**
- A fake extension: a tiny Go SOCKS5 server built by the test, signed with a test key through a test hook.
- Lazy start and idle stop, readiness timeout, a crash loop reaching "failed", stale-pid cleanup, the Windows job object.

**Compile**
- The per-resolver `direct` inbounds and their rule go before the DNS hijack. This runs through `TestCheckDefaultAndRichProfiles`.

**End to end**
- A separate job, not in `make test`: build MasterDnsVPN's client and server from the pinned commit, run the server on `127.0.0.1:<port>` as the "resolver", and send a download through Linker.
- Plus `tun-e2e`, to show the sidecar's queries leave via direct, not the TUN.

## 8. Milestones and effort

| # | What | Days |
|---|---|---|
| 1 | Manifest and signing in Go; `extensions.yml` with signing, attestations, macOS notarization; the lock file | 3–4 |
| 2 | Extension manager: install, update, remove, offline install, per-platform folders, OpenWrt `nobody` | 3–4 |
| 3 | Sidecar runtime: front listener, lazy start, readiness, crash and backoff, logs, Windows job object | 3–4 |
| 4 | Compiler: per-resolver direct inbounds, socks outbound, tests | 1–2 |
| 5 | MasterDnsVPN adapter: profile, validation, config, import of its TOML/JSON, docs, server notes; upstream patch PR | 3 |
| 6 | API, CLI, UI (Settings › Extensions, Add line), five languages, phone "not available", screenshots | 3 |
| 7 | e2e job, router memory measurement, the Windows Defender check | 2 |
| | **Total** | **about 18–22** |

Milestones 1–4 are the mechanism. They are useful on their own and reviewable before MasterDnsVPN.

## 9. Decisions for the owner

1. **Signing key:** an Ed25519 key in a GitHub environment secret, approved by the owner on each run (recommended). Or an offline key that the owner uses to sign manifests by hand.
2. **Where extensions are published:** this repository with `ext-*` tags (recommended: one place, existing proxy fallback), or a separate `linker-extensions` repository.
3. **Encryption:** refuse methods 0, 1, 2 and 4; allow 3 with a warning; default to 5 (recommended). This means existing servers that use upstream's XOR default must be reconfigured before Linker connects to them.
4. **Phones:** no extensions on iOS or Android (recommended). Bundling MasterDnsVPN in the Android APK would be a separate decision.
5. **Upstream:** send them the small patch (exit codes, Enter prompt), and carry it until it is merged (recommended).
6. **Risk to accept:** antivirus. Windows Defender and others sometimes flag DNS-tunnel tools as "HackTool". We would check each build with Defender before release and say in the docs what to do if it is quarantined.
