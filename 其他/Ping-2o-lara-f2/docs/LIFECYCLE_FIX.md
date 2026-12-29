# Lifecycle / hang / black-screen fix

> **AI-generated security research.** Owner device + Apple shipped firmware; coordinated
> disclosure. Target: iPhone 16e (`iPhone17,5`), iOS 27.0 RC `24A435`.

## Symptoms

After backgrounding/minimizing lara or triggering lara's Respring, reopening the app could
hang or show a black screen while the system itself stayed alive (no kernel panic). If the
app was killed while the socket-carrier KRW was active, the kernel could also panic in
`sbflush` when the carrier socket was closed with the fake mbuf still installed.

## Root causes

1. **Stuck respring overlay.** `laramgr.respring()` set `showrespring = true` and nothing
   ever reset it. `lara.swift` renders a full-screen `respringview` WKWebView with
   `.brightness(-1.0)` over the whole app; `updateUIView` also reloaded the HTML on every
   SwiftUI update. After SpringBoard respawned, the black overlay remained over the app.
2. **No lifecycle teardown.** `handleScenePhase` only called `mgr.rcdestroy()` when
   `rcready`, and `rcdestroy` ran asynchronously. It never closed the socket-carrier KRW,
   never restored the carrier socket queue/page, and never cleaned up when the app was
   terminated. A suspended/killed app could leave the carrier active and/or leave
   RemoteCall exception state (synthetic thread, original-thread exception actions,
   JOP-disable bit, `task_exc_guard`) attached to SpringBoard, wedging the target UI.
3. **Logger capture interaction.** In autorun modes stdout was redirected to
   `lara_autorun.log`; `Logger.stopcapture()` later restored the original stdout, hiding
   lifecycle diagnostics. The lifecycle test mode now bypasses Logger capture so the
   receipt log stays complete.
4. **RemoteCall init message-ordering race.** During synthetic-thread creation,
   `thread_resume` can make the synthetic thread's guard trap arrive before the original
   thread's return fault at `FAKE_LR`. The old call path assumed the first message was the
   original return fault and misclassified the guard, leaving a broken fallback session.
   `rc_term_resume_synthetic()` now collects both messages by exception type/PC before
   switching threads.

## Fixes

- `laramgr.respring()` now tears down KRW/RemoteCall first, shows the one-shot overlay,
  and auto-clears it after 2 s (also cleared on foreground). `respringview` loads the
  respring HTML only once via a Coordinator.
- `laramgr.teardownForLifecycle(reason:)` runs on `scenePhase` `.inactive`/`.background`
  and `UIApplication.willTerminateNotification`:
  1. sets UI state unavailable (`dsready=false`, `rcready=false`, VFS/SBX false);
  2. destroys `RemoteCall` (`sbProc` and lazy `ytProc`) on a serial cleanup queue;
  3. calls `ds_fini()` → `krw_fini()` → `SOCKET_CARRIER DEINIT` (restores socket queue,
     closes fds, unmaps locked 16 KiB page, unloads ANE models);
  4. waits (bounded 3 s semaphore) so teardown completes before suspension.
- On foreground (`handleSceneBecameActive`) lara clears the respring overlay and, if it
  was ready before backgrounding, re-runs `mgr.run()` (slide/cache validation via
  `SLIDE_CACHE HIT/VERIFIED`, carrier re-init) and then re-initializes RemoteCall on the
  current SpringBoard target.
- `ds_request_cancel()` / `krw_request_cancel()` cancel an in-flight exploit init loop;
  lifecycle teardown is deferred until `ds_run` exits, preventing carrier/init races.
- `libkrw.m` installs fatal-signal cleanup handlers (`SIGSEGV/SIGBUS/SIGILL/SIGTRAP/
  SIGABRT/SIGTERM/SIGINT`) that call `krw_socket_close()` before `_exit`.
- `ytProc` is created lazily only when the YouTube tweak is invoked (no RemoteCall init at
  app launch).
- RemoteCall destroy keeps target-alive checks (`procbypid` + `proc_task`) before writing
  `task_exc_guard`/thread flags, so a respawned/dead target is never touched.

## Device validation (`slopius/phase27/receipts/`)

- `-lifetest` background/foreground cycles: `scene inactive` → `perform teardown begin` →
  `cleanupQueue: destroy remote call done` → `ds_fini` → `SOCKET_CARRIER DEINIT PASS
  queue_restored=1` → `scene active` → `SLIDE_CACHE HIT/VERIFIED` → `SOCKET_CARRIER ACTIVE`
  → RemoteCall synthetic switch success. SpringBoard pid stayed stable (`37`).
- Respring test path: `mgr.respring()` runs the same synchronous teardown before showing
  the overlay; overlay is one-shot and auto-cleared.
- Final device state after reboot: iOS 27.0 (24A435), booted/unlocked, no new kernel
  panic (panic count 52; latest is the earlier temporary diagnostic panic 52).


## Additional carrier hardening

- The socket carrier is now guarded by a recursive mutex. Carrier setup,
  teardown, reads and writes cannot interleave, so lifecycle suspension on the
  cleanup queue cannot close fds/unmap the shared page while exploit
  initialization or a RemoteCall worker is still using it.
- Background suspension also sets a carrier-suspended flag. A concurrent
  `krw_init` that reaches socket setup while backgrounded is refused and
  continues on the ANE backend instead of activating a carrier the system may
  kill. Foreground clears the flag; if exploit init finished on ANE or setup
  was skipped, the carrier is restored once (via the `SceneResume` grant) after
  the app is active.
- Status-port session identity now reads the shared CHRemote session's pid and
  monotonic process generation, so a same-SpringBoard background/foreground
  handoff preserves valid identity and a respawn invalidates stale pointers.
- Graceful termination (`willTerminate`) requests cancellation and waits up to
  two seconds for an in-flight `ds_run()` to exit before `ds_fini()`/`krw_fini()`
  runs on the cleanup queue, avoiding an ANE teardown race.
