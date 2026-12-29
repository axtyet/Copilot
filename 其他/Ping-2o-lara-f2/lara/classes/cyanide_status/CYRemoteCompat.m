//
//  CYRemoteCompat.m
//  lara — compatibility layer for ported status/theming/system tweaks.
//  Uses lara's RemoteCall primitive; contains no exploit code.
//
//  The helper implementation lives in CHRemote.m (shared with the Home /
//  SpringBoard ports). This file keeps the status-port session/lifecycle glue
//  and forwards every r_* helper to the namespaced ch_r_* implementation so
//  both halves use the same cached main-thread dispatch and error tracking.
//

#import "CYRemoteCompat.h"
#import "CYRemoteCompatBridge.h"
#import "themer.h"
#import "../../kexploit/TaskRop/RemoteCall.h"
#import "../../kexploit/krw_bridge.h"
#import "../../kexploit/utils.h"
#import "../../kexploit/pe/apfs.h"

#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <pthread.h>
#import <stdarg.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>
#import <errno.h>

NSString * const kSettingsSnowBoardLiteEnabled = @"SnowBoardLiteEnabled";
NSString * const kSettingsSnowBoardLiteSelectedThemeID = @"SnowBoardLiteSelectedThemeID";

static RemoteCall *gCYProc = nil;
static bool gCYProcOwned = false;
static pthread_mutex_t gCYProcLock = PTHREAD_MUTEX_INITIALIZER;
static bool gCYVarRW = false;
static bool gCYQuiesced = false;
static RemoteCallInitFailure gCYFailure = RemoteCallInitFailureNone;
static uint32_t gCYFailurePid = 0;

void cy_set_external_proc(RemoteCall *proc)
{
    pthread_mutex_lock(&gCYProcLock);
    gCYProc = proc;
    gCYProcOwned = false;
    gCYFailure = RemoteCallInitFailureNone;
    pthread_mutex_unlock(&gCYProcLock);
    if (proc && [proc.processName isEqualToString:@"SpringBoard"]) {
        themer_note_session((int)proc.pid, proc.taskAddr);
    }
    // Keep the shared helper session on the same process (idempotent).
    ch_remote_set_session(proc);
}

void cy_set_var_rw(int ready)
{
    gCYVarRW = ready != 0;
}

// Wait for any in-flight ported RemoteCall (NSBar/StatBar timers etc.) and
// detach the external process pointer before the session is destroyed.
// Without this, background teardown could race an in-flight call and leave
// SpringBoard/lara wedged.
void cy_quiesce_external_proc(void)
{
    __atomic_store_n(&gCYQuiesced, true, __ATOMIC_SEQ_CST);
    // Wait for an in-flight direct-address call (if any) and drain whole
    // SpringBoard operations before clearing/destroying the session.
    pthread_mutex_lock(&gCYProcLock);
    pthread_mutex_unlock(&gCYProcLock);
    ch_remote_quiesce(true);
}

void cy_resume_external_proc(void)
{
    __atomic_store_n(&gCYQuiesced, false, __ATOMIC_SEQ_CST);
    ch_remote_quiesce(false);
}

void cy_clear_external_proc_preserving_theme(bool preserveTheme)
{
    // Block and drain any in-flight whole operation / RPC before dropping the session.
    __atomic_store_n(&gCYQuiesced, true, __ATOMIC_SEQ_CST);
    ch_remote_quiesce(true);
    pthread_mutex_lock(&gCYProcLock);
    RemoteCall *cur = gCYProc;
    gCYProc = nil;
    gCYProcOwned = false;
    pthread_mutex_unlock(&gCYProcLock);
    RemoteCall *shared = ch_remote_get_session();
    RemoteCall *active = cur ?: shared;
    bool keepTheme = preserveTheme && active != nil && !active.isBroken && active.isTargetAlive;
    if (!keepTheme) {
        // SpringBoard pid/task changed, session is broken, or explicit teardown:
        // drop cached remote pointers so later runs never touch stale objects.
        themer_forget_remote_state();
    }
    ch_remote_set_session(nil);
}

void cy_clear_external_proc_if_matches(RemoteCall *proc, bool preserveTheme)
{
    if (!proc) return;
    pthread_mutex_lock(&gCYProcLock);
    RemoteCall *cur = gCYProc;
    pthread_mutex_unlock(&gCYProcLock);
    RemoteCall *shared = ch_remote_get_session();
    if (cur != proc && shared != proc) return;
    cy_clear_external_proc_preserving_theme(preserveTheme);
}

void cy_clear_external_proc(void)
{
    cy_clear_external_proc_preserving_theme(false);
}

uint64_t do_remote_call_stable(int timeout, const char *name,
                               uint64_t x0, uint64_t x1, uint64_t x2, uint64_t x3,
                               uint64_t x4, uint64_t x5, uint64_t x6, uint64_t x7)
{
    return ch_r_dlsym_call(timeout, name, x0, x1, x2, x3, x4, x5, x6, x7);
}

uint64_t do_remote_call_stable_addr(int timeout, uint64_t pcAddr, const char *name,
                                    uint64_t x0, uint64_t x1, uint64_t x2, uint64_t x3,
                                    uint64_t x4, uint64_t x5, uint64_t x6, uint64_t x7)
{
    if (__atomic_load_n(&gCYQuiesced, __ATOMIC_SEQ_CST)) return 0;
    return ch_r_call_addr(timeout, pcAddr, name, x0, x1, x2, x3, x4, x5, x6, x7);
}

int init_remote_call(const char *process, bool useMigFilterBypass)
{
    if (!process || !process[0]) {
        gCYFailure = RemoteCallInitFailureProcessMissing;
        return -1;
    }
    gCYFailure = RemoteCallInitFailureNone;
    gCYFailurePid = 0;
    if (!ds_is_ready()) {
        gCYFailure = RemoteCallInitFailureKRWUnavailable;
        return -1;
    }
    if (proc_find_by_name(process) == 0) {
        gCYFailure = RemoteCallInitFailureProcessMissing;
        return -1;
    }
    RemoteCall *proc = [[RemoteCall alloc] initWithProcess:@(process)
                                         useMigFilterBypass:useMigFilterBypass];
    if (!proc) {
        gCYFailure = RemoteCallInitFailureOther;
        return -1;
    }
    pthread_mutex_lock(&gCYProcLock);
    if (gCYProcOwned && gCYProc) {
        [gCYProc destroyRemoteCall];
    }
    gCYProc = proc;
    gCYProcOwned = true;
    pthread_mutex_unlock(&gCYProcLock);
    __atomic_store_n(&gCYQuiesced, false, __ATOMIC_SEQ_CST);
    // Do not clear the lifecycle operation-drain gate here; only a real
    // foreground resume (cy_resume_external_proc) may reopen admission.
    ch_remote_clear_quiesced();
    ch_remote_set_session(proc);
    return 0;
}

int init_remote_call_with_first_exception_timeout(const char *process, bool useMigFilterBypass, int timeoutMS)
{
    (void)timeoutMS;
    return init_remote_call(process, useMigFilterBypass);
}

int init_remote_call_original_thread_only_with_first_exception_timeout(const char *process, bool useMigFilterBypass, int timeoutMS)
{
    (void)timeoutMS;
    return init_remote_call(process, useMigFilterBypass);
}

int destroy_remote_call(void)
{
    pthread_mutex_lock(&gCYProcLock);
    RemoteCall *proc = gCYProc;
    bool owned = gCYProcOwned;
    gCYProc = nil;
    gCYProcOwned = false;
    pthread_mutex_unlock(&gCYProcLock);
    if (ch_remote_get_session() == proc) ch_remote_set_session(nil);
    if (proc && owned) {
        [proc destroyRemoteCall];
    }
    return 0;
}

void abandon_remote_call(void)
{
    pthread_mutex_lock(&gCYProcLock);
    gCYProc = nil;
    gCYProcOwned = false;
    pthread_mutex_unlock(&gCYProcLock);
    if (ch_remote_get_session() != nil) ch_remote_set_session(nil);
}

bool remote_call_has_local_state(void) { return gCYProc != nil; }
void remote_call_set_next_init_target_threads(const char *process, int count) { (void)process; (void)count; }
void remote_call_set_next_init_original_thread(void) { rc_set_next_init_no_synthetic(1); }
void remote_call_set_verbose(bool on) { (void)on; }
int remote_call_last_init_injected(void) { return 1; }
uint64_t remote_call_last_init_trap_ms(void) { return 0; }
int remote_call_current_pid(void)
{
    // The shared CHRemote session is the authoritative binding (Tweak Loader
    // and SnowBoard Lite bind it directly, not only via gCYProc).
    RemoteCall *p = ch_remote_get_session();
    if (!p) {
        pthread_mutex_lock(&gCYProcLock);
        p = gCYProc;
        pthread_mutex_unlock(&gCYProcLock);
    }
    return p ? (int)p.pid : 0;
}
uint64_t remote_call_current_process_generation(void)
{
    // Use the shared monotonic generation: it survives a same-SpringBoard
    // session handoff (background/foreground) and increments on a respawn,
    // unlike hashing a RemoteCall object address that malloc may reuse.
    if (!ch_remote_get_session()) return 0;
    return ch_remote_call_current_process_generation();
}
bool remote_call_current_success(void)
{
    return (gCYProc != nil || ch_remote_get_session() != nil) && ch_r_last_call_ok();
}
bool remote_call_last_call_ok(void) { return ch_r_last_call_ok(); }
uint64_t remote_call_total_calls(void) { return ch_r_perf_round_trips(); }
bool remote_call_uses_vphone_bridge(void) { return false; }
RemoteCallInitFailure remote_call_last_init_failure(void) { return gCYFailure; }
uint32_t remote_call_last_init_failure_pid(void) { return gCYFailurePid; }

const char *remote_call_init_failure_description(RemoteCallInitFailure failure)
{
    switch (failure) {
        case RemoteCallInitFailureNone: return "none";
        case RemoteCallInitFailureKRWUnavailable: return "kernel access is not ready";
        case RemoteCallInitFailureProcessMissing: return "process not running";
        case RemoteCallInitFailureInvalidTask: return "invalid task";
        case RemoteCallInitFailureExceptionPort: return "exception port unavailable";
        case RemoteCallInitFailureTaskGuard: return "task guard unavailable";
        case RemoteCallInitFailureLocalThread: return "local thread setup failed";
        case RemoteCallInitFailureNoTargetThreads: return "no target threads";
        case RemoteCallInitFailureFirstExceptionTimeout: return "first exception timed out";
        case RemoteCallInitFailureLifecycleGated: return "app left foreground";
        case RemoteCallInitFailureHelperWedged: return "remote-call helper wedged";
        default: return "remote call init failed";
    }
}

bool remote_read(uint64_t src, void *dst, uint64_t size) { return ch_remote_read(src, dst, size); }
uint64_t remote_read64(uint64_t src) { return ch_remote_read64(src); }
bool remote_write(uint64_t dst, const void *src, uint64_t size) { return ch_remote_write(dst, src, size); }
bool remote_write64(uint64_t dst, uint64_t val) { return ch_remote_write64(dst, val); }
bool remote_writeStr(uint64_t dst, const char *str) { return ch_remote_writeStr(dst, str); }

void log_user(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    vprintf(fmt, ap);
    va_end(ap);
    fflush(stdout);
}

// ---- Helper forwards -----------------------------------------------------

bool r_last_call_ok(void) { return ch_r_last_call_ok(); }
bool r_last_main_ok(void) { return ch_r_last_main_ok(); }
bool r_last_main_sent(void) { return ch_r_last_main_sent(); }
bool r_last_async_maybe_ran(void) { return ch_r_last_async_maybe_ran(); }

uint32_t r_settle_us(uint32_t usec) { return ch_r_settle_us(usec); }
void r_settle_set_mode(int mode) { ch_r_settle_set_mode(mode); }
int r_settle_get_mode(void) { return ch_r_settle_get_mode(); }
void r_perf_report(const char *label) { ch_r_perf_report(label); }
void r_perf_reset(void) { ch_r_perf_reset(); }
uint64_t r_perf_round_trips(void) { return ch_r_perf_round_trips(); }
void r_perf_snapshot(RPerfSnapshot *out) { ch_r_perf_snapshot((void *)out); }

bool r_is_objc_ptr(uint64_t ptr) { return ch_r_is_objc_ptr(ptr); }

uint64_t r_dlsym_call(int timeout, const char *fnName,
                      uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3,
                      uint64_t a4, uint64_t a5, uint64_t a6, uint64_t a7)
{
    return ch_r_dlsym_call(timeout, fnName, a0, a1, a2, a3, a4, a5, a6, a7);
}

uint64_t r_alloc_str(const char *s) { return ch_r_alloc_str(s); }
void r_free(uint64_t ptr) { ch_r_free(ptr); }
uint64_t r_sel(const char *name) { return ch_r_sel(name); }
uint64_t r_class(const char *name) { return ch_r_class(name); }
uint64_t r_msg(uint64_t obj, uint64_t sel,
               uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3)
{
    return ch_r_msg(obj, sel, a0, a1, a2, a3);
}
uint64_t r_msg2(uint64_t obj, const char *selName,
                uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3)
{
    return ch_r_msg2(obj, selName, a0, a1, a2, a3);
}
uint64_t r_msg_main_raw(uint64_t obj, uint64_t sel,
                        const void *a0, size_t a0Size,
                        const void *a1, size_t a1Size,
                        const void *a2, size_t a2Size,
                        const void *a3, size_t a3Size)
{
    return ch_r_msg_main_raw(obj, sel, a0, a0Size, a1, a1Size, a2, a2Size, a3, a3Size);
}
uint64_t r_msg2_main_raw(uint64_t obj, const char *selName,
                         const void *a0, size_t a0Size,
                         const void *a1, size_t a1Size,
                         const void *a2, size_t a2Size,
                         const void *a3, size_t a3Size)
{
    return ch_r_msg2_main_raw(obj, selName, a0, a0Size, a1, a1Size, a2, a2Size, a3, a3Size);
}
uint64_t r_msg_main(uint64_t obj, uint64_t sel,
                    uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3)
{
    return ch_r_msg_main(obj, sel, a0, a1, a2, a3);
}
uint64_t r_msg2_main(uint64_t obj, const char *selName,
                     uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3)
{
    return ch_r_msg2_main(obj, selName, a0, a1, a2, a3);
}
bool r_msg2_main_async(uint64_t obj, const char *selName,
                       uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3)
{
    return ch_r_msg2_main_async(obj, selName, a0, a1, a2, a3);
}
bool r_msg2_main_raw_async(uint64_t obj, const char *selName,
                           const void *a0, size_t a0Size,
                           const void *a1, size_t a1Size,
                           const void *a2, size_t a2Size,
                           const void *a3, size_t a3Size)
{
    return ch_r_msg2_main_raw_async(obj, selName, a0, a0Size, a1, a1Size, a2, a2Size, a3, a3Size);
}
bool r_msg2_main_struct_ret(uint64_t obj, const char *selName,
                            void *outBuf, size_t outSize,
                            const void *a0, size_t a0Size,
                            const void *a1, size_t a1Size,
                            const void *a2, size_t a2Size,
                            const void *a3, size_t a3Size)
{
    return ch_r_msg2_main_struct_ret(obj, selName, outBuf, outSize,
                                     a0, a0Size, a1, a1Size, a2, a2Size, a3, a3Size);
}
int r_invoke_after_delay(uint64_t obj, const char *selName, const void *a0, size_t a0Size, double delay)
{
    return ch_r_invoke_after_delay(obj, selName, a0, a0Size, delay);
}
uint64_t r_perform_main(uint64_t obj, uint64_t sel, uint64_t object, bool wait)
{
    return ch_r_perform_main(obj, sel, object, wait);
}
uint64_t r_cfstr(const char *s) { return ch_r_cfstr(s); }
uint64_t r_nsstr_retained(const char *s) { return ch_r_nsstr_retained(s); }
bool r_responds(uint64_t obj, const char *selName) { return ch_r_responds(obj, selName); }
bool r_responds_main(uint64_t obj, const char *selName) { return ch_r_responds_main(obj, selName); }
uint64_t r_ivar_value(uint64_t obj, const char *ivarName) { return ch_r_ivar_value(obj, ivarName); }
uint64_t r_msg2_main_retained(uint64_t obj, const char *selName)
{
    return ch_r_msg2_main_retained(obj, selName);
}
void r_release(uint64_t obj) { ch_r_release(obj); }
int r_array_items_of_class(uint64_t array, uint64_t cls, uint64_t *out, int cap)
{
    return ch_r_array_items_of_class(array, cls, out, cap);
}
uint64_t r_invocation_retained(uint64_t sample, const char *selName,
                               const void *arg, size_t argSize)
{
    return ch_r_invocation_retained(sample, selName, arg, argSize);
}
bool r_invocation_invoke_main(uint64_t inv, uint64_t target)
{
    return ch_r_invocation_invoke_main(inv, target);
}
bool r_read_nsstring(uint64_t str, char *out, size_t outLen)
{
    return ch_r_read_nsstring(str, out, outLen);
}

// ---- file-system / platform shims --------------------------------------

int check_sandbox_var_rw(void)
{
    if (gCYVarRW) return 0;
    if (access("/private/var/mobile/Library/Preferences", R_OK | W_OK | X_OK) == 0) return 0;
    return -1;
}

bool cy_prepare_var_rw(void)
{
    if (gCYVarRW) return true;
    if (check_sandbox_var_rw() == 0) { gCYVarRW = true; return true; }
    return false;
}

int borrow_sandbox_ext(const char *donor) { (void)donor; return check_sandbox_var_rw(); }
int patch_sandbox_ext(void) { return check_sandbox_var_rw(); }
bool krw_persistence_consume_launchd_root_file_token(void) { return check_sandbox_var_rw() == 0; }

int vnode_apfs_chmod(const char *path, mode_t mode)
{
    if (!path) return -1;
    if (ds_is_ready()) {
        int r = apfs_mod(path, mode);
        if (r == 0) return 0;
    }
    return chmod(path, mode);
}

int vnode_apfs_chown(const char *path, uid_t uid, gid_t gid)
{
    if (!path) return -1;
    if (ds_is_ready()) {
        int r = apfs_own(path, uid, gid);
        if (r == 0) return 0;
    }
    return chown(path, uid, gid);
}

bool excport_gate_blocked(void) { return false; }
