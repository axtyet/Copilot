/*
 * Freestanding ARMv8.3-A cave: AppleSEPKeyStore rsep shim for A12Z SEPOS.
 *
 * 1. Skips `sks` cmd 13 (`__ipc_make_system_keybag_v1`, wedges `sks`) and
 *    records `special_bag -> (real_handle, owner_tok)` in-kernel.
 * 2. Serves `sks` cmd 45 (`__ipc_get_system_keybag`) from the table and
 *    excludes sel 0x83 from handle rewriting.
 * 3. Tracks per-thread `(real_handle, owner_tok)` hints, blocks cmd 27
 *    (`client_terminate`) for owning tokens, and translates `msg+0x58` (`tok`)
 *    in `sep_deliver_msg_gated` when `msg+0x60 == hint_handle`.
 * 4. In `sel 7` (`aks_get_lock_state`), only falls back to state `0x4` on
 *    error for unmounted device bags (`handle == 0 || handle == -6`).
 *
 * Never logs keys, secrets, nonces, tokens or device identifiers.
 */

#include <stdint.h>

extern void aks_get_sys_resume(void);
extern void aks_eff_actual_resume(void);
extern void aks_eff_kpi_resume(void);
extern void aks_unload_kb_resume(void);
extern int aks_sep_deliver_msg_orig(void *aks, void *ctx, uint32_t cmd, void *msg);
extern void aks_sel7_ok_cont(void);
extern void aks_sel7_err_orig(void);
extern void aks_sel7_ret_ok(void);

#define MAX_BAG_ALIASES  8
#define MAX_THREAD_HINTS 16

struct bag_alias {
    uint64_t owner_tok;
    int32_t special_bag;
    int32_t real_handle;
    uint8_t used;
};

struct thread_tok_hint {
    uint64_t thread_id;
    uint64_t owner_tok;
    int32_t real_handle;
    uint8_t used;
};

static volatile uint32_t g_alias_lock;
static struct bag_alias g_aliases[MAX_BAG_ALIASES];
static struct thread_tok_hint g_hints[MAX_THREAD_HINTS];

static inline uint64_t cur_thread(void) {
    uint64_t t;
    __asm__ volatile("mrs %0, tpidr_el1" : "=r"(t));
    return t;
}

__attribute__((noinline))
static void alias_lock(void) {
    while (__atomic_exchange_n(&g_alias_lock, 1u, __ATOMIC_ACQUIRE) != 0u) {
        __asm__ volatile("yield");
    }
}

__attribute__((noinline))
static void alias_unlock(void) {
    __atomic_store_n(&g_alias_lock, 0u, __ATOMIC_RELEASE);
}

__attribute__((noinline))
static struct bag_alias *find_alias_locked(int32_t key, int by_real) {
    for (int i = 0; i < MAX_BAG_ALIASES; i++) {
        if (!g_aliases[i].used) continue;
        int32_t v = by_real ? g_aliases[i].real_handle : g_aliases[i].special_bag;
        if (v == key) return &g_aliases[i];
    }
    return 0;
}

__attribute__((noinline))
static struct thread_tok_hint *find_hint_locked(uint64_t tid) {
    for (int i = 0; i < MAX_THREAD_HINTS; i++) {
        if (g_hints[i].used && g_hints[i].thread_id == tid) {
            return &g_hints[i];
        }
    }
    return 0;
}

/* PAC-safe resume trampolines (keep original `bti c` at +0, jump past +8). */
__attribute__((naked, noinline))
int aks_get_sys_orig(void *cb, void *ctx, uint64_t tok, int32_t special_bag, int32_t *out_h) {
    __asm__ volatile(
        "pacibsp\n"
        "sub sp, sp, #0x150\n"
        "b aks_get_sys_resume\n"
    );
}

__attribute__((naked, noinline))
int aks_eff_actual_orig(void *uc, uint32_t sel, int32_t in_h, int32_t *out_h) {
    __asm__ volatile(
        "pacibsp\n"
        "sub sp, sp, #0xc0\n"
        "b aks_eff_actual_resume\n"
    );
}

__attribute__((naked, noinline))
int aks_eff_kpi_orig(int32_t in_h, int32_t *out_h) {
    __asm__ volatile(
        "pacibsp\n"
        "stp x20, x19, [sp, #-0x20]!\n"
        "b aks_eff_kpi_resume\n"
    );
}

__attribute__((naked, noinline))
int aks_unload_kb_orig(void *aks, uint64_t tok, int32_t handle) {
    __asm__ volatile(
        "pacibsp\n"
        "stp x24, x23, [sp, #-0x40]!\n"
        "b aks_unload_kb_resume\n"
    );
}

__attribute__((naked, noinline))
void aks_sel7_err_fallback(void) {
    __asm__ volatile(
        "cbnz w0, 1f\n"
        "b    aks_sel7_ok_cont\n"
        "1:\n"
        "ldr  w8, [sp, #0xcc]\n"
        "cbz  w8, 2f\n"
        "cmn  w8, #6\n"
        "b.eq 2f\n"
        "b    aks_sel7_err_orig\n"
        "2:\n"
        "mov  w8, #4\n"
        "str  w8, [sp, #0xd0]\n"
        "b    aks_sel7_ret_ok\n"
    );
}

__attribute__((noinline))
static void resolve_and_hint(int32_t *out_h) {
    uint64_t tid = cur_thread();
    int32_t h = *out_h;
    alias_lock();
    struct bag_alias *a = find_alias_locked(h, 0);
    if (a != 0) {
        *out_h = a->real_handle;
    } else if (h > 0) {
        a = find_alias_locked(h, 1);
    }
    struct thread_tok_hint *t = find_hint_locked(tid);
    if (a != 0) {
        if (t == 0) {
            for (int i = 0; i < MAX_THREAD_HINTS; i++) {
                if (!g_hints[i].used) { t = &g_hints[i]; break; }
            }
            if (t == 0) t = &g_hints[tid & (MAX_THREAD_HINTS - 1)];
        }
        t->thread_id = tid;
        t->real_handle = a->real_handle;
        t->owner_tok = a->owner_tok;
        t->used = 1;
    } else if (t != 0) {
        t->used = 0;
    }
    alias_unlock();
}

int aks_make_system_keybag_shim(void *cb, void *ctx, uint64_t tok, int32_t handle, int32_t special_bag,
                                const void *secret, uint32_t secret_len, uint64_t flags) {
    (void)cb; (void)ctx; (void)secret; (void)secret_len; (void)flags;
    alias_lock();
    struct bag_alias *a = find_alias_locked(special_bag, 0);
    if (a == 0) {
        for (int i = 0; i < MAX_BAG_ALIASES; i++) {
            if (!g_aliases[i].used) { a = &g_aliases[i]; break; }
        }
    }
    if (a != 0) {
        a->special_bag = special_bag;
        a->real_handle = handle;
        a->owner_tok = tok;
        a->used = 1;
    }
    alias_unlock();
    return 0;
}

int aks_get_system_keybag_wrap(void *cb, void *ctx, uint64_t tok, int32_t special_bag, int32_t *out_h) {
    alias_lock();
    struct bag_alias *a = find_alias_locked(special_bag, 0);
    int32_t real = a ? a->real_handle : 0;
    alias_unlock();
    if (a != 0) {
        if (out_h != 0) *out_h = real;
        return 0;
    }
    return aks_get_sys_orig(cb, ctx, tok, special_bag, out_h);
}

int aks_effective_bag_handle_actual_wrap(void *uc, uint32_t sel, int32_t in_h, int32_t *out_h) {
    int ret = aks_eff_actual_orig(uc, sel, in_h, out_h);
    if (ret == 0 && out_h != 0 && sel != 4u && sel != 0x79u && sel != 0x83u) {
        resolve_and_hint(out_h);
    }
    return ret;
}

int aks_effective_bag_handle_kpi_wrap(int32_t in_h, int32_t *out_h) {
    int ret = aks_eff_kpi_orig(in_h, out_h);
    if (ret == 0 && out_h != 0) {
        resolve_and_hint(out_h);
    }
    return ret;
}

int aks_unload_keybag_wrap(void *aks, uint64_t tok, int32_t handle) {
    int32_t real_h = 0;
    uint64_t owner_tok = tok;
    int mode = 0;
    alias_lock();
    struct bag_alias *a = find_alias_locked(handle, 0);
    if (a != 0) {
        real_h = a->real_handle;
        owner_tok = a->owner_tok;
        a->used = 0;
        mode = 1;
    } else if (handle > 0 && find_alias_locked(handle, 1) != 0) {
        mode = 2;
    }
    alias_unlock();
    if (mode == 1) {
        return aks_unload_kb_orig(aks, owner_tok, real_h);
    }
    if (mode == 2) {
        return 0;
    }
    return aks_unload_kb_orig(aks, tok, handle);
}

int aks_sep_deliver_msg_wrap(void *aks, void *ctx, uint32_t cmd, void *msg) {
    if (msg != 0) {
        uint8_t *m = (uint8_t *)msg;
        uint64_t *tok_p = (uint64_t *)(m + 0x58);
        if (cmd == 27u) {
            uint64_t tok = *tok_p;
            int owned = 0;
            alias_lock();
            for (int i = 0; i < MAX_BAG_ALIASES; i++) {
                if (g_aliases[i].used && g_aliases[i].owner_tok == tok) {
                    owned = 1;
                    break;
                }
            }
            alias_unlock();
            if (owned) return 0;
        } else if (cmd != 3u && cmd != 13u && cmd != 45u) {
            int32_t *h_p = (int32_t *)(m + 0x60);
            int32_t orig_h = *h_p;
            int32_t new_h = orig_h;
            uint64_t new_tok = 0;
            int do_swap = 0;
            alias_lock();
            if (orig_h < 0) {
                struct bag_alias *a = find_alias_locked(orig_h, 0);
                if (a != 0) {
                    new_h = a->real_handle;
                    new_tok = a->owner_tok;
                    do_swap = 1;
                }
            } else {
                struct thread_tok_hint *t = find_hint_locked(cur_thread());
                if (t != 0 && orig_h == t->real_handle) {
                    new_tok = t->owner_tok;
                    do_swap = 1;
                }
            }
            alias_unlock();
            if (do_swap) {
                uint64_t orig_tok = *tok_p;
                *tok_p = new_tok;
                *h_p = new_h;
                int ret = aks_sep_deliver_msg_orig(aks, ctx, cmd, msg);
                *tok_p = orig_tok;
                *h_p = orig_h;
                return ret;
            }
        }
    }
    return aks_sep_deliver_msg_orig(aks, ctx, cmd, msg);
}
