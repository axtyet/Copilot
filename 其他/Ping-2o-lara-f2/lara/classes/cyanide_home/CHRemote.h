//
//  CHRemote.h
//  lara-f2 — Cyanide Home/SpringBoard port
//
//  Thin Objective-C runtime helper layer built on lara's RemoteCall.
//  Ported/adapted from Cyanide's remote_objc helper (AGPL-3.0, kolbicz/Cyanide)
//  and wired to lara's RemoteCall primitive instead of Cyanide's exploit.
//

#ifndef CHREMOTE_H
#define CHREMOTE_H

#import <stdint.h>
#import <stdbool.h>
#import <stddef.h>
#import <stdarg.h>
#ifdef __OBJC__
#import <Foundation/Foundation.h>
#import "../../kexploit/TaskRop/RemoteCall.h"
#endif

#define R_TIMEOUT 5

// Namespace the home-port remote helpers to avoid duplicate symbols with the
// status-port CYRemoteCompat layer (both implement the same r_* API).
#define r_alloc_str ch_r_alloc_str
#define r_array_items_of_class ch_r_array_items_of_class
#define r_cfstr ch_r_cfstr
#define r_class ch_r_class
#define r_dlsym_call ch_r_dlsym_call
#define r_free ch_r_free
#define r_invocation_invoke_main ch_r_invocation_invoke_main
#define r_invocation_retained ch_r_invocation_retained
#define r_invoke_after_delay ch_r_invoke_after_delay
#define r_is_objc_ptr ch_r_is_objc_ptr
#define r_ivar_value ch_r_ivar_value
#define r_last_async_maybe_ran ch_r_last_async_maybe_ran
#define r_last_call_ok ch_r_last_call_ok
#define r_last_main_ok ch_r_last_main_ok
#define r_last_main_sent ch_r_last_main_sent
#define r_msg ch_r_msg
#define r_msg2 ch_r_msg2
#define r_msg2_main ch_r_msg2_main
#define r_msg2_main_async ch_r_msg2_main_async
#define r_msg2_main_raw ch_r_msg2_main_raw
#define r_msg2_main_raw_async ch_r_msg2_main_raw_async
#define r_msg2_main_retained ch_r_msg2_main_retained
#define r_msg2_main_struct_ret ch_r_msg2_main_struct_ret
#define r_msg_main ch_r_msg_main
#define r_msg_main_raw ch_r_msg_main_raw
#define r_nsstr_retained ch_r_nsstr_retained
#define r_perf_report ch_r_perf_report
#define r_perf_reset ch_r_perf_reset
#define r_perf_round_trips ch_r_perf_round_trips
#define r_perf_snapshot ch_r_perf_snapshot
#define r_perform_main ch_r_perform_main
#define r_read_nsstring ch_r_read_nsstring
#define r_release ch_r_release
#define r_responds ch_r_responds
#define r_responds_main ch_r_responds_main
#define r_sel ch_r_sel
#define r_settle_get_mode ch_r_settle_get_mode
#define r_settle_set_mode ch_r_settle_set_mode
#define r_settle_us ch_r_settle_us
#define remote_call_current_pid ch_remote_call_current_pid
#define remote_call_current_process_generation ch_remote_call_current_process_generation
#define remote_call_uses_vphone_bridge ch_remote_call_uses_vphone_bridge


NS_ASSUME_NONNULL_BEGIN

#ifdef __OBJC__
// Bind the global session used by all r_* helpers to lara's current RemoteCall
// (normally mgr.sbProc). Pass nil to clear.
void ch_remote_set_session(RemoteCall * _Nullable proc);
RemoteCall * _Nullable ch_remote_get_session(void);
bool ch_remote_session_is_broken(void);
bool ch_remote_begin_operation(void);
void ch_remote_end_operation(void);
void ch_remote_begin_drain(void);
void ch_remote_wait_drain(void);
void ch_remote_quiesce(bool on);
void ch_remote_clear_quiesced(void);
bool ch_remote_is_quiesced(void);
void ch_remote_set_debug_calls(int on);
#endif

// Log sink: prints to stdout and forwards to a Swift-installed callback so the
// lara UI log gets the messages as well.
void ch_set_log_callback(void (* _Nullable cb)(const char * _Nullable message));
void ch_logf(const char *fmt, ...) __attribute__((format(printf, 1, 2)));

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

void r_settle_set_mode(int mode);
int r_settle_get_mode(void);

void r_perf_report(const char *label);
void r_perf_reset(void);
uint64_t r_perf_round_trips(void);
typedef struct {
    uint64_t rcCalls;
    uint64_t mainCalls;
    uint64_t mainWaitUS;
    uint64_t settleSleptUS;
} RPerfSnapshot;
void r_perf_snapshot(RPerfSnapshot *out);
uint64_t r_perform_main(uint64_t obj, uint64_t sel, uint64_t object, bool wait);
uint64_t r_cfstr(const char *s);
uint64_t r_nsstr_retained(const char *s);
bool     r_responds(uint64_t obj, const char *selName);
enum { R_DELAY_NOT_SCHEDULED = 0, R_DELAY_SCHEDULED = 1, R_DELAY_UNKNOWN = 2 };
int      r_invoke_after_delay(uint64_t obj, const char *selName, const void *a0, size_t a0Size, double delay);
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
bool     r_read_nsstring(uint64_t str, char *out, size_t outLen);

// Low-level memory helpers on the active session.
bool     ch_remote_read(uint64_t src, void *dst, uint64_t size);
uint64_t ch_remote_read64(uint64_t src);
bool     ch_remote_write(uint64_t dst, const void *src, uint64_t size);
bool     ch_remote_write64(uint64_t dst, uint64_t value);
bool     ch_remote_writeStr(uint64_t dst, const char *str);
int      remote_call_current_pid(void);
uint64_t remote_call_current_process_generation(void);
bool     remote_call_uses_vphone_bridge(void);

NS_ASSUME_NONNULL_END

#endif /* CHREMOTE_H */
