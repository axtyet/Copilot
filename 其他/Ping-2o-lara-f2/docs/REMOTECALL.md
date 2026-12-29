# RemoteCall / vm_map fixes (iOS 27.0, 24A435)

> **AI-generated security research.** Owner device + Apple shipped firmware; coordinated
> disclosure. Target: iPhone 16e (`iPhone17,5`), iOS 27.0 RC `24A435`.

## 1. Cyanide-derived synthetic worker thread

Reference: `kolbicz/Cyanide` (`Cyanide/TaskRop/RemoteCall.m`, `VM.m`, `Thread.m`).
Our Terminus-derived port initially parked the target's active/main thread for the whole
session (hard UI lag). It now follows Cyanide's architecture:

1. Short-lived Terminus session on a target thread only to run
   `pthread_create_suspended_np` inside the target.
2. Find the new thread, resolve its Mach port with `remoteRead64` +
   `pthread_mach_thread_np`.
3. Install our exception port on the synthetic thread through the kernel-authorized TRO
   swap helper (no direct `thread_ro` writes): block `thread_set_exception_ports_internal`
   in `lck_mtx_lock`, patch the spilled `tro` local at `fp-0x48` (24A435 LR after lock
   `0xfffffff00abe5564`), release helper.
4. Verify action[12] (EXC_GUARD) and action[1] (BAD_ACCESS) point to our port.
5. Disable target-thread user JOP (`thread+0x100` bit 0) so exception-reply states use the
   NO_PTRAUTH conversion path (required for platform tasks such as SpringBoard).
6. Inject guard AST (`task_exc_guard` MP_DELIVER + `mach_exc_info` + thread/CPU AST),
   resume the synthetic thread, and park it on the guard exception.
7. Restore the original thread's original state, **leaving its JOP-disable bit set until
   destroy** (clearing it immediately after `statereply` races the kernel's async
   exception-reply conversion and makes the restored thread fault). Clear guard
   AST/mach_exc_info before replying so the restored thread cannot take a second guard.
8. Session calls now run on the synthetic thread; SpringBoard's main thread is never parked.

`rc_term_resume_synthetic()` collects both the original thread's return fault
(`pc == 0x401`) and the synthetic thread's EXC_GUARD trap regardless of arrival order;
the old code assumed the first message was the original return fault.

## 2. Cleanup / target-alive checks

- Destroy replies `pthread_exit(0)` to the synthetic thread's pending exception (JOP
  disabled accepts raw PC), confirms the thread left the target thread list, restores the
  original thread's JOP flags, clears the original thread's exception action via TRO swap
  with port 0, clears guard state, restores `task_exc_guard`, then destroys the port.
- `rc_term_task_still_alive()` (walk `procbypid(pid)` → `proc_task`) gates every target
  task/thread write, preventing `proc_task` UAF writes if the target respawned/died.
- No direct `thread_ro` writes are performed.

## 3. vm_map 64-bit tagged pointer / VM_OBJECT_NULL auto-fault

27.0 `vm_map_entry` (size `0x40`) has a 4-byte `vm_entry_lock` at `+0x00`, next `+0x08`,
start `+0x10`, end `+0x18`, bitfields `+0x20/+0x24`, and a **64-bit tagged object pointer
at `+0x28`**:

| raw | meaning |
|---|---|
| `0` | `VM_OBJECT_NULL` (fresh anonymous mapping, not faulted yet) |
| `raw & 3 == 0` | direct `vm_object*` (`raw & ~3`) |
| `raw == 1` | `kernel_object_default` sentinel (not mappable) |
| `raw & 3 == 3` | submap (`raw & ~3`) |

`vmgetptr` handles tags explicitly. `vm_map_copy` entries written by
`vmcreateshmemwithobj` store a 64-bit tag-0 object pointer. `vmmapentryneedsfault()` checks
`entry+0x28 == 0` and returns protection bits from `entry+0x38`; `get_shmemForPage:`
auto-faults the target page with remote `memset(page,0,PAGE_SIZE)` (writable) or
`memchr(page,0xff,1)` (read-only) and retries `vmmapremotepage`.

## 4. Verified device results

Final build (`slopius/phase26/receipts/build_signed13.log`) on 24A435:

- `RemoteCall init OK` (synthetic thread switched; original SpringBoard thread restored)
- `remote getpid ret=0x25 (37) target_pid=37 match=1`
- `remote mmap ret=0x7fb4c1c000`
- `(vm) VM_OBJECT_NULL ... (unfaulted anon)` → auto-fault retry
- `remote_write64 wr=1 remoteRead64=0x4141414141414141 match=1`
- `target alive=1 pid=37`, `original thread actions cleared=1`
- `SOCKET_CARRIER DEINIT PASS queue_restored=1`
- SpringBoard pid stable `37` before/after; no main-thread parking.

See `slopius/93_cyanide_remotecall.md`, `slopius/94_vmmap_fix.md`,
`slopius/96_vmmap_device.md`, and `slopius/97_lifecycle_fix.md` for receipts/panics.
