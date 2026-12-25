# macOS Preview acceptance — 2026-12-01

Tested main `3026839` plus the Preview CLI isolation fix in `172c44c`.
The privileged Preview Helper was upgraded once. The installed official App,
official Helper, profile, port 10808 and system-proxy configuration were not
changed. No credentials or subscriptions were copied into test profiles.

## Method

Each scenario used a private temporary home, Preview API port 9098, a separate
proxy port (27896 / 27897), and `dev.linker.helper.preview`. The test node was a
SOCKS hop through the existing official proxy at 127.0.0.1:10808. Its own process
paths bypassed the test TUN to avoid a routing loop. Only the active outer node's
server hostname was given a direct-DNS exception.

The opt-in Go test `TestPreviewAcceptanceDriver` runs the actual daemon with a
real local core and Preview Helper. It waits for a private `request-handoff`
marker, calls `handOffToHelper`, then cancels `daemon.Run`, exercising its real
`Shutdown` path. The real Preview desktop App is subsequently launched with the
same test home and resumes the Helper core. This is a daemon-to-native-App
handoff test, not an online installer/package-replacement test.

A separate watchdog stops only the Preview Helper after six minutes if the
controller fails. Cleanup compares each network service's complete DNS output
and the OS system-proxy output with their before-test snapshots, stops the
Preview core, closes the test App and restores the prior Preview CLI symlink.

## Results

| Check | Normal | Enhanced |
| --- | ---: | ---: |
| Repeated curl requests through Preview | 65 | 45 |
| Failed requests followed by recovery | 3 | 0 |
| Largest observed success-to-success gap | 0.7115 s | 0.4998 s |
| Helper core survived old daemon exit | Pass | Pass |
| Native Preview App resumed the core | Pass | Pass |
| OS proxy remained unchanged at official 10808 | Pass | Pass |
| Closed requests read after native takeover | 28 | 27 |
| Recorded download bytes | 267,238 | 378,363 |
| DNS identical after cleanup | Pass | Pass |
| Official profile hash unchanged | Pass | Pass |

The curl monitor used a local HTTP target through the explicit Preview proxy,
with roughly 50 ms between probes. This separates proxy availability from public
network latency. The largest observed gap includes probe scheduling overhead;
it is an observed bound for these runs, not a guarantee of zero interruption or
preservation of an established streaming connection.

Additional enhanced-mode checks passed:

- Google returned HTTP 204 without an explicit application proxy setting.
- Google A records were in Fake IP range 198.18.0.0/15; a site explicitly routed
  direct received real addresses.
- Two network services pointed at the Helper's loopback resolver; their Helper
  records were `applied`.
- Turning enhanced mode off took **0.7571 s**, with the proxy core remaining in
  the Helper in normal mode.
- Both DNS entries reported `restored` after the Helper read them back. An
  independent `networksetup` reread exactly matched the original DNS snapshots;
  the session journal had a stop time and zero pending/failed DNS entries.
- The explicit Tailscale bypass was enabled and the local machine's MagicDNS
  name resolved through 100.100.100.100.
- The real native WebKit audit page rendered, with the short final navigation
  item and distinct icon. Screenshots stay private; they contain local network
  information and are not checked into the public repository.

The audit correctly reported incomplete collection because an unprivileged
`lsof` could not see the root-owned port-53 listener. That limitation must not be
converted into an all-clear verdict.

Two preliminary runs used an invalid test fixture: direct-DNS exceptions for
*all* imported node servers included an unused node whose server was
`www.google.com`, incorrectly forcing the Google probe direct. The fixture was
corrected to the active outer node before collecting the enhanced results above.
No product DNS change was needed for that failure.

## Boundaries still requiring acceptance

- No other Tailscale peer was online. Two-device tailnet IP/name/SSH access and
  direct-versus-DERP comparisons remain unverified.
- Tailscale startup orders, off/on combinations, accepted subnet routes and exit
  node configuration changes were not exercised. Do not claim full coexistence.
- Sleep/wake, Wi-Fi switching, live privileged failure injection and simultaneous
  external DNS edits were not exercised. DNS error/retry preservation remains
  covered by isolated unit tests rather than fault injection on the user's DNS.
- Preview never owned the real system-proxy setting. It remained on the official
  proxy throughout. The owned-proxy handoff state is covered with the recording
  proxy adapter in `TestUpdateHandsTheCoreToTheHelper`.

## Opt-in driver

Normal `make test` skips the live driver. It must only be run in a prepared
Preview environment: no official TUN listener, a matching Preview Helper already
installed and idle, a six-minute independent cleanup watchdog, and a private home
whose basename starts with `linker-preview-acceptance-` beneath the OS temp dir.
The driver deliberately installs no Helper, enables no system proxy and adds no
production debug API. Compile it with the same build tags and version linker
flags as the Preview bundle, pass `LINKER_ACCEPTANCE_HOME`, and run only
`-test.run=^TestPreviewAcceptanceDriver$`. Drive the private home through the CLI
with an explicit `--home`; write `request-handoff` only after continuous probes
are running. Wait for the driver to exit before opening the real Preview App.
