//
//  CYRemoteCompatBridge.h
//  lara — exposes the namespaced CHRemote helpers to the status-port
//  CYRemoteCompat layer so both use one tested RemoteCall/ObjC implementation.
//

#ifndef CYRemoteCompatBridge_h
#define CYRemoteCompatBridge_h

#import <stdint.h>
#import <stdbool.h>
#import <stddef.h>
#ifdef __OBJC__
#import <Foundation/Foundation.h>
#import "../../kexploit/TaskRop/RemoteCall.h"
#endif

#ifdef __OBJC__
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

uint64_t ch_remote_call_current_process_generation(void);
bool ch_remote_read(uint64_t src, void *dst, uint64_t size);
uint64_t ch_remote_read64(uint64_t src);
bool ch_remote_write(uint64_t dst, const void *src, uint64_t size);
bool ch_remote_write64(uint64_t dst, uint64_t value);
bool ch_remote_writeStr(uint64_t dst, const char *str);

uint64_t ch_r_call_addr(int timeout, uint64_t pcAddr, const char *fnName,
                        uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3,
                        uint64_t a4, uint64_t a5, uint64_t a6, uint64_t a7);
uint64_t ch_r_dlsym_call(int timeout, const char *fnName,
                         uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3,
                         uint64_t a4, uint64_t a5, uint64_t a6, uint64_t a7);
uint64_t ch_r_alloc_str(const char *s);
void ch_r_free(uint64_t ptr);
uint64_t ch_r_sel(const char *name);
uint64_t ch_r_class(const char *name);
uint64_t ch_r_msg(uint64_t obj, uint64_t sel,
                  uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3);
uint64_t ch_r_msg2(uint64_t obj, const char *selName,
                   uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3);
uint64_t ch_r_msg_main(uint64_t obj, uint64_t sel,
                       uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3);
uint64_t ch_r_msg2_main(uint64_t obj, const char *selName,
                        uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3);
bool ch_r_msg2_main_async(uint64_t obj, const char *selName,
                          uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3);
bool ch_r_last_async_maybe_ran(void);
bool ch_r_msg2_main_raw_async(uint64_t obj, const char *selName,
                              const void *a0, size_t a0Size,
                              const void *a1, size_t a1Size,
                              const void *a2, size_t a2Size,
                              const void *a3, size_t a3Size);
bool ch_r_last_call_ok(void);
bool ch_r_last_main_ok(void);
bool ch_r_last_main_sent(void);
uint64_t ch_r_msg_main_raw(uint64_t obj, uint64_t sel,
                           const void *a0, size_t a0Size,
                           const void *a1, size_t a1Size,
                           const void *a2, size_t a2Size,
                           const void *a3, size_t a3Size);
uint64_t ch_r_msg2_main_raw(uint64_t obj, const char *selName,
                            const void *a0, size_t a0Size,
                            const void *a1, size_t a1Size,
                            const void *a2, size_t a2Size,
                            const void *a3, size_t a3Size);
bool ch_r_msg2_main_struct_ret(uint64_t obj, const char *selName,
                               void *outBuf, size_t outSize,
                               const void *a0, size_t a0Size,
                               const void *a1, size_t a1Size,
                               const void *a2, size_t a2Size,
                               const void *a3, size_t a3Size);
uint32_t ch_r_settle_us(uint32_t usec);
void ch_r_settle_set_mode(int mode);
int ch_r_settle_get_mode(void);
void ch_r_perf_report(const char *label);
void ch_r_perf_reset(void);
uint64_t ch_r_perf_round_trips(void);
void ch_r_perf_snapshot(void *out);
uint64_t ch_r_perform_main(uint64_t obj, uint64_t sel, uint64_t object, bool wait);
uint64_t ch_r_cfstr(const char *s);
uint64_t ch_r_nsstr_retained(const char *s);
bool ch_r_responds(uint64_t obj, const char *selName);
int ch_r_invoke_after_delay(uint64_t obj, const char *selName,
                            const void *a0, size_t a0Size, double delay);
bool ch_r_responds_main(uint64_t obj, const char *selName);
bool ch_r_is_objc_ptr(uint64_t ptr);
uint64_t ch_r_ivar_value(uint64_t obj, const char *ivarName);
uint64_t ch_r_msg2_main_retained(uint64_t obj, const char *selName);
void ch_r_release(uint64_t obj);
int ch_r_array_items_of_class(uint64_t array, uint64_t cls, uint64_t *out, int cap);
uint64_t ch_r_invocation_retained(uint64_t sample, const char *selName,
                                  const void *arg, size_t argSize);
bool ch_r_invocation_invoke_main(uint64_t inv, uint64_t target);
bool ch_r_read_nsstring(uint64_t str, char *out, size_t outLen);

#endif /* CYRemoteCompatBridge_h */
