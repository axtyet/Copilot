//
//  CYRemoteCompat.h
//  lara — compatibility layer for ported status/theming/system tweaks.
//  Adapted from Cyanide's remote_objc helpers (AGPL-3.0, kolbicz/Cyanide) to
//  lara's single RemoteCall primitive. No exploit code lives here.
//

#ifndef CYRemoteCompat_h
#define CYRemoteCompat_h

#import <Foundation/Foundation.h>
#import <stdint.h>
#import <stdbool.h>
#import <stddef.h>
#import <sys/types.h>
#import <sys/stat.h>

#import "../../kexploit/TaskRop/RemoteCall.h"

#define R_TIMEOUT 5

typedef struct {
    uint64_t rcCalls;
    uint64_t mainCalls;
    uint64_t mainWaitUS;
    uint64_t settleSleptUS;
} RPerfSnapshot;

enum { R_DELAY_NOT_SCHEDULED = 0, R_DELAY_SCHEDULED = 1, R_DELAY_UNKNOWN = 2 };

typedef enum {
    RemoteCallInitFailureNone = 0,
    RemoteCallInitFailureKRWUnavailable,
    RemoteCallInitFailureProcessMissing,
    RemoteCallInitFailureInvalidTask,
    RemoteCallInitFailureExceptionPort,
    RemoteCallInitFailureTaskGuard,
    RemoteCallInitFailureLocalThread,
    RemoteCallInitFailureNoTargetThreads,
    RemoteCallInitFailureFirstExceptionTimeout,
    RemoteCallInitFailureLifecycleGated,
    RemoteCallInitFailureHelperWedged,
    RemoteCallInitFailureOther,
} RemoteCallInitFailure;

#ifdef __cplusplus
extern "C" {
#endif

// ---- session / lifecycle ------------------------------------------------
void cy_set_external_proc(RemoteCall *proc);
void cy_clear_external_proc(void);
void cy_clear_external_proc_preserving_theme(bool preserveTheme);
void cy_clear_external_proc_if_matches(RemoteCall * _Nullable proc, bool preserveTheme);
void cy_quiesce_external_proc(void);
void cy_resume_external_proc(void);
void cy_stop_all_status_overlays(void);
void cy_set_var_rw(int ready);
bool cy_prepare_var_rw(void);
void log_user(const char *fmt, ...) __attribute__((format(printf, 1, 2)));

int init_remote_call(const char *process, bool useMigFilterBypass);
int init_remote_call_with_first_exception_timeout(const char *process, bool useMigFilterBypass, int timeoutMS);
int init_remote_call_original_thread_only_with_first_exception_timeout(const char *process, bool useMigFilterBypass, int timeoutMS);
int destroy_remote_call(void);
void abandon_remote_call(void);
bool remote_call_has_local_state(void);
void remote_call_set_next_init_target_threads(const char *process, int count);
void remote_call_set_next_init_original_thread(void);
void remote_call_set_verbose(bool on);
int remote_call_last_init_injected(void);
uint64_t remote_call_last_init_trap_ms(void);
int remote_call_current_pid(void);
uint64_t remote_call_current_process_generation(void);
bool remote_call_current_success(void);
bool remote_call_last_call_ok(void);
uint64_t remote_call_total_calls(void);
bool remote_call_uses_vphone_bridge(void);
RemoteCallInitFailure remote_call_last_init_failure(void);
uint32_t remote_call_last_init_failure_pid(void);
const char *remote_call_init_failure_description(RemoteCallInitFailure failure);

bool remote_read(uint64_t src, void *dst, uint64_t size);
uint64_t remote_read64(uint64_t src);
bool remote_write(uint64_t dst, const void *src, uint64_t size);
bool remote_write64(uint64_t dst, uint64_t val);
bool remote_writeStr(uint64_t dst, const char *str);

uint64_t do_remote_call_stable(int timeout, const char *name,
                               uint64_t x0, uint64_t x1, uint64_t x2, uint64_t x3,
                               uint64_t x4, uint64_t x5, uint64_t x6, uint64_t x7);
uint64_t do_remote_call_stable_addr(int timeout, uint64_t pcAddr, const char *name,
                                    uint64_t x0, uint64_t x1, uint64_t x2, uint64_t x3,
                                    uint64_t x4, uint64_t x5, uint64_t x6, uint64_t x7);

// ---- remote ObjC helpers ------------------------------------------------
uint64_t r_alloc_str(const char *s);
void     r_free(uint64_t ptr);
uint64_t r_sel(const char *name);
uint64_t r_class(const char *name);
uint64_t r_msg(uint64_t obj, uint64_t sel,
               uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3);
uint64_t r_msg2(uint64_t obj, const char *selName,
                uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3);
uint64_t r_msg_main(uint64_t obj, uint64_t sel,
                    uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3);
uint64_t r_msg2_main(uint64_t obj, const char *selName,
                     uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3);
bool     r_msg2_main_async(uint64_t obj, const char *selName,
                           uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3);
bool     r_last_async_maybe_ran(void);
bool     r_msg2_main_raw_async(uint64_t obj, const char *selName,
                               const void *a0, size_t a0Size,
                               const void *a1, size_t a1Size,
                               const void *a2, size_t a2Size,
                               const void *a3, size_t a3Size);
bool     r_last_call_ok(void);
bool     r_last_main_ok(void);
bool     r_last_main_sent(void);
uint64_t r_msg_main_raw(uint64_t obj, uint64_t sel,
                        const void *a0, size_t a0Size,
                        const void *a1, size_t a1Size,
                        const void *a2, size_t a2Size,
                        const void *a3, size_t a3Size);
uint64_t r_msg2_main_raw(uint64_t obj, const char *selName,
                         const void *a0, size_t a0Size,
                         const void *a1, size_t a1Size,
                         const void *a2, size_t a2Size,
                         const void *a3, size_t a3Size);
bool     r_msg2_main_struct_ret(uint64_t obj, const char *selName,
                                void *outBuf, size_t outSize,
                                const void *a0, size_t a0Size,
                                const void *a1, size_t a1Size,
                                const void *a2, size_t a2Size,
                                const void *a3, size_t a3Size);
uint32_t r_settle_us(uint32_t usec);
void     r_settle_set_mode(int mode);
int      r_settle_get_mode(void);
void     r_perf_report(const char *label);
void     r_perf_reset(void);
uint64_t r_perf_round_trips(void);
void     r_perf_snapshot(RPerfSnapshot *out);
uint64_t r_perform_main(uint64_t obj, uint64_t sel, uint64_t object, bool wait);
uint64_t r_cfstr(const char *s);
uint64_t r_nsstr_retained(const char *s);
bool     r_responds(uint64_t obj, const char *selName);
bool     r_responds_main(uint64_t obj, const char *selName);
bool     r_is_objc_ptr(uint64_t ptr);
uint64_t r_ivar_value(uint64_t obj, const char *ivarName);
uint64_t r_dlsym_call(int timeout, const char *fnName,
                      uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3,
                      uint64_t a4, uint64_t a5, uint64_t a6, uint64_t a7);
uint64_t r_msg2_main_retained(uint64_t obj, const char *selName);
void     r_release(uint64_t obj);
int      r_array_items_of_class(uint64_t array, uint64_t cls, uint64_t *out, int cap);
uint64_t r_invocation_retained(uint64_t sample, const char *selName,
                               const void *arg, size_t argSize);
bool     r_invocation_invoke_main(uint64_t inv, uint64_t target);
int      r_invoke_after_delay(uint64_t obj, const char *selName, const void *a0, size_t a0Size, double delay);
bool     r_read_nsstring(uint64_t str, char *out, size_t outLen);

// ---- file-system / platform shims --------------------------------------
int check_sandbox_var_rw(void);
int borrow_sandbox_ext(const char *donor);
int patch_sandbox_ext(void);
bool krw_persistence_consume_launchd_root_file_token(void);
int vnode_apfs_chmod(const char *path, mode_t mode);
int vnode_apfs_chown(const char *path, uid_t uid, gid_t gid);
bool excport_gate_blocked(void);
uint64_t proc_find_by_name(const char *name);

// Shared UserDefaults keys used by the ported SnowBoard Lite implementation.
extern NSString * const kSettingsSnowBoardLiteEnabled;
extern NSString * const kSettingsSnowBoardLiteSelectedThemeID;

#ifdef __cplusplus
}
#endif

#endif /* CYRemoteCompat_h */
