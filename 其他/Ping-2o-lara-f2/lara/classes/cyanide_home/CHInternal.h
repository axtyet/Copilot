//
//  CHInternal.h
//  lara-f2 — Cyanide Home/SpringBoard port (internal helpers)
//

#ifndef CHINTERNAL_H
#define CHINTERNAL_H

#import "CHome.h"

int ch_ios_major_version(void);
uint64_t ch_try_msg0(uint64_t obj, const char *selName);
uint64_t ch_object_class(uint64_t obj);
void ch_read_class_name(uint64_t obj, char *out, size_t outLen);
void ch_log_target(const char *label, uint64_t obj);
uint64_t ch_resolve_ivar_target(uint64_t obj, uint64_t cls, const char *name);
bool ch_poke_pointer_ivar(uint64_t obj, uint64_t cls, const char *name, uint64_t value);
bool ch_poke_bool_ivar(uint64_t obj, uint64_t cls, const char *name, bool value);
bool ch_poke_double_ivar(uint64_t obj, uint64_t cls, const char *name, double value);
bool ch_force_method_zero(const char *className, const char *selectorName);

void ch_main_set_needs_layout(uint64_t view, const char *tag);
void ch_refresh_root_folder_after_app_library_change(uint64_t rootFC, uint64_t rootView);
int ch_remove_double_tap_to_lock(void);

void ch_journal_begin(CHTweak tweak);
void ch_journal_write(uint64_t addr, const void *newValue, int size, uint64_t obj, uint64_t cls);
void ch_journal_method(uint64_t method, uint64_t origImp, uint64_t patchedImp);
void ch_journal_record(NSString *type, uint64_t addr, uint64_t orig, uint64_t patched,
                       int size, uint64_t obj, uint64_t cls);

#endif /* CHINTERNAL_H */
