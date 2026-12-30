/*
 * plugin_host_cave.c - Apple's programs that load plug-ins of other developers run without pointer signing, as on macOS
 *
 * macOS switches the "A" keys off for these programs (process_is_plugin_host() in bsd/kern/mach_loader.c): the shells,
 * perl, ruby and Tcl, and every program of Apple that may load foreign code (audio drivers and Audio Units, MIDI,
 * Spotlight importers, old screen savers and preference panes, printer drivers, PAM and SSH modules). Nearly all
 * plug-ins are plain arm64 code, and dyld loads that into an arm64e program only when the kernel tells it
 * "ptrauth_disabled=1". iPadOS compiles this out (XNU_TARGET_OS_OSX), and dyld says
 *   incompatible architecture (have 'arm64', need 'arm64e')
 *
 * macOS decides when the program has been loaded, because its rights are known only then, and calls
 * pmap_disable_user_jop(). The PPL of iPadOS has no such call: only pmap_create_options() can switch the keys off. So
 *   cave_plugin_host_before  runs before load_machfile() creates the address space. If this program has been started
 *                            before, its signature is still there, and the address space is made the right way at once.
 *   cave_plugin_host_loaded  runs when the program has been loaded. If only now it turns out to be a plug-in host, the
 *                            address space is thrown away, and load_machfile() begins again with IMGPF_NOJOP. Nothing
 *                            has been committed at this point: the old program of an exec still runs.
 *   cave_plugin_host_policy  opts these programs out of the strict rules for Mach messages, as macOS does with
 *                            task_disable_mach_hardening().
 * All the rest is in the iPadOS kernel, because plain arm64 programs need it, too.
 *
 * kern.plugin_hosts: 0 = off, 1 = on, 2 = only if the caller asks for it (posix_spawnattr_disable_ptr_auth_a_keys_np)
 *
 * Compiled with -mgeneral-regs-only -Oz.
 */

#include <stdint.h>

#ifndef PLUGIN_HOSTS_DEFAULT
#define PLUGIN_HOSTS_DEFAULT 0
#endif

/* struct image_params */
#define IP_VP          0x20u
#define IP_FLAGS       0x48u
#define IP_ARCH_OFFSET 0x90u

#define IMGPF_ASKED                      0x00000080u /* ours. macOS: IMGPF_3P_PLUGINS, unused in iPadOS */
#define IMGPF_PLUGIN_HOST_DISABLE_A_KEYS 0x00002000u
#define IMGPF_NOJOP                      0x80000000u

#define CSB_PLATFORM 0xdcu       /* struct cs_blob.csb_platform_flags, bit 0: csb_platform_binary */

#define LR_THREADSTATE    0x98u  /* load_result_t */
#define LR_THREADSTATE_SZ 0xa0u

#define OID_AUTO_INT_RW 0xc0c00002u /* CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_KERN | CTLFLAG_LOCKED */

#define FIELD(type, p, off) (*(type *)((uint8_t *)(p) + (off)))

extern void *csvnode_get_blob(void *vp, int64_t offset);
extern const char *csblob_get_identity(void *blob);
/* IOUserClient::copyClientEntitlementVnode() */
extern void *copy_entitlement(void *vp, int64_t offset, const char *name);
extern void vm_map_deallocate(void *map);
extern void kfree_ext(void *heap, void *p, uint64_t size);
extern void sysctl_register_oid(void *oid);
extern int sysctl_handle_int(void *oidp, void *arg1, int arg2, void *req);
extern uint8_t k_heap_data[];      /* KHEAP_DATA_PRIVATE */
extern void *k_boolean_false[];    /* kOSBooleanFalse */
extern uint8_t k_sysctl_kern_children[];

static uint32_t g_mode; /* kern.plugin_hosts */
static uint32_t g_ready;
static uint64_t g_oid[11]; /* struct sysctl_oid */

static const char k_override[] = "com.apple.private.security.override-plugin-host-detection";

/* Library validation is off: a good sign that a program loads plug-ins */
static const char k_rights[] =
    "com.apple.security.cs.disable-library-validation\0"
    "com.apple.private.cs.automator-plugins\0"
    "com.apple.private.security.clear-library-validation\0";

/* From /System/Library/Security/HardeningExceptions.plist. These are beginnings, as in macOS. */
static const char k_names[] =
    "com.apple.perl5\0"
    "com.apple.perl\0"
    "org.python.python\0"
    "com.apple.expect\0"
    "com.tcltk.wish\0"
    "com.tcltk.tclsh\0"
    "com.apple.ruby\0"
    "com.apple.bash\0"
    "com.apple.zsh\0"
    "com.apple.ksh\0"
    "com.apple.sh\0";

/* object->release() */
__attribute__((naked, noinline)) static void os_release(void *object) {
    __asm__ volatile(
        "ldr  x16, [x0]\n"
        "mov  x17, x0\n"
        "movk x17, #0xcda1, lsl #48\n"
        "autda x16, x17\n"
        "ldr  x8, [x16, #0x28]!\n"
        "movk x16, #0x3a87, lsl #48\n"
        "braa x8, x16\n"
    );
}

static __attribute__((noinline)) int has_right(void *imgp, const char *name) {
    void *value = copy_entitlement(FIELD(void *, imgp, IP_VP), FIELD(int64_t, imgp, IP_ARCH_OFFSET), name);
    if (!value) return 0;
    os_release(value);
    return value != k_boolean_false[0];
}

static const char *next(const char *s) {
    while (*s++) {}
    return s;
}

/* Sets IMGPF_NOJOP and returns 1 if this program is a plug-in host. */
static __attribute__((noinline)) int plugin_host(void *imgp) {
    uint32_t mode = __atomic_load_n(&g_mode, __ATOMIC_RELAXED);
    uint32_t flags = FIELD(uint32_t, imgp, IP_FLAGS);
    uint32_t wanted = flags & IMGPF_PLUGIN_HOST_DISABLE_A_KEYS;
    if (!mode || (mode == 2 && !wanted)) return 0;
    if (flags & (IMGPF_NOJOP | IMGPF_ASKED)) return 0; /* no arm64e program, or asked before it was loaded */

    void *blob = csvnode_get_blob(FIELD(void *, imgp, IP_VP), FIELD(int64_t, imgp, IP_ARCH_OFFSET));
    if (!blob) return 0;
    flags |= IMGPF_ASKED;
    FIELD(uint32_t, imgp, IP_FLAGS) = flags;
    if (!(FIELD(uint8_t, blob, CSB_PLATFORM) & 1)) return 0;
    const char *id = csblob_get_identity(blob);
    if (!id) return 0;

    if (has_right(imgp, k_override)) {
        if (!wanted) return 0;
        goto host;
    }
    for (const char *s = k_rights; *s; s = next(s)) {
        if (has_right(imgp, s)) goto host;
    }
    for (const char *s = k_names; *s; s = next(s)) {
        const char *a = s, *b = id;
        while (*a && *a == *b) a++, b++;
        if (!*a) goto host;
    }
    return 0;
host:
    FIELD(uint32_t, imgp, IP_FLAGS) = flags | IMGPF_NOJOP;
    return 1;
}

static __attribute__((noinline)) void add_sysctl(void) {
    static const char name[] = "plugin_hosts", format[] = "I";
    uint64_t *oid = g_oid;
    uint64_t v = (uint64_t)k_sysctl_kern_children;
    uint64_t ctx = ((uint64_t)oid & 0x0000ffffffffffffull) | (0xdb49ull << 48);
    __asm__ volatile("pacda %0, %1" : "+r"(v) : "r"(ctx));
    oid[0] = v;                                                      /* oid_parent */
    oid[2] = ((uint64_t)OID_AUTO_INT_RW << 32) | 0xffffffffull;      /* oid_number = OID_AUTO, oid_kind */
    oid[3] = (uint64_t)&g_mode;                                      /* oid_arg1 */
    oid[5] = (uint64_t)name;                                         /* oid_name */
    v = (uint64_t)&sysctl_handle_int;
    ctx = 0x0e2eull;
    __asm__ volatile("pacia %0, %1" : "+r"(v) : "r"(ctx));
    oid[6] = v;                                                      /* oid_handler */
    oid[7] = (uint64_t)format;                                       /* oid_fmt */
    oid[8] = (uint64_t)name;                                         /* oid_descr */
    oid[9] = 1;                                                      /* oid_version */
    g_mode = PLUGIN_HOSTS_DEFAULT;
    sysctl_register_oid(oid);
}

int cave_plugin_host_first(void *imgp) {
    if (!__atomic_exchange_n(&g_ready, 1u, __ATOMIC_ACQ_REL)) add_sysctl(); /* the first program: launchd */
    return plugin_host(imgp);
}

int cave_plugin_host_again(void *imgp, void *result, void *map) {
    if (!plugin_host(imgp)) return 0;
    void *state = FIELD(void *, result, LR_THREADSTATE);
    if (state) {
        FIELD(void *, result, LR_THREADSTATE) = 0;
        kfree_ext(k_heap_data, state, FIELD(uint64_t, result, LR_THREADSTATE_SZ));
    }
    vm_map_deallocate(map);
    return 1;
}

/* load_machfile(): `ldr w9, [x20, #ip_flags]` for the flags of pmap_create_options().
 * x20 = imgp, x8 = task is alive. */
__attribute__((naked)) void cave_plugin_host_before(void) {
    __asm__ volatile(
        "stp  x29, x30, [sp, #-0x20]!\n"
        "mov  x29, sp\n"
        "str  x8, [sp, #0x10]\n"
        "mov  x0, x20\n"
        "bl   cave_plugin_host_first\n"
        "ldr  x8, [sp, #0x10]\n"
        "ldp  x29, x30, [sp], #0x20\n"
        "ldr  w9, [x20, #0x48]\n"
        "ret\n"
    );
}

/* load_machfile(): `mov x0, x20` after parse_machfile() has succeeded. x24 = result, x21 = map, [sp, #0x48] = task. */
__attribute__((naked)) void cave_plugin_host_loaded(void) {
    __asm__ volatile(
        "stp  x29, x30, [sp, #-0x10]!\n"
        "mov  x29, sp\n"
        "mov  x0, x20\n"
        "mov  x1, x24\n"
        "mov  x2, x21\n"
        "bl   cave_plugin_host_again\n"
        "ldp  x29, x30, [sp], #0x10\n"
        "cbnz w0, 1f\n"
        "mov  x0, x20\n"
        "ret\n"
        "1:\n"
        "ldr  x8, [sp, #0x48]\n"
        "b    load_machfile_begin\n"
    );
}

/* ipc_policy_for_task(): `csel w9, w9, w10, ne` chooses the strict rules for a program of Apple. x19 = task. */
__attribute__((naked)) void cave_plugin_host_policy(void) {
    __asm__ volatile(
        "csel w9, w9, w10, ne\n"
        "b.eq 1f\n"
        "adrp x10, %0\n"
        "ldr  w10, [x10, :lo12:%0]\n"
        "cbz  w10, 1f\n"
        "ldrb w10, [x19, #0x358]\n"  /* task->disable_user_jop */
        "cbz  w10, 1f\n"
        "mov  w9, #1\n"              /* IPC_SPACE_POLICY_DEFAULT */
        "1:\n"
        "b    ipc_policy_resume\n"
        :: "S"(&g_mode)
    );
}
