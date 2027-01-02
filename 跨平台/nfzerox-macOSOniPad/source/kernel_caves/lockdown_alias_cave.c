/*
 * lockdown_alias_cave.c - v44: register security.mac.lockdown_mode_state_public.
 *
 * The macOS 27.3.1 libsystem_darwin _os_lockdown_mode_enabled() dispatch_once
 * block queries sysctlbyname("security.mac.lockdown_mode_state_public") and
 * aborts via _abort_report_np() if that sysctl is missing (ENOENT).  The
 * 23H250 base kernel only exposes the private
 * security.mac.lockdown_mode_state OID.  Register an extra public OID under
 * the extensible security.mac node, backed by the same lockdown_mode_state
 * int but formatted as an 8-byte quad (which libsystem_darwin expects).
 * The private name stays intact for dyld/WebCore/LockdownMode etc.
 */

#include <stdint.h>

struct sysctl_oid {
    void *oid_parent;
    void *oid_link_next;
    int32_t oid_number;
    int32_t oid_kind;
    void *oid_arg1;
    int32_t oid_arg2;
    int32_t oid_pad;
    const char *oid_name;
    void *oid_handler;
    const char *oid_fmt;
    const char *oid_descr;
    int32_t oid_version;
    int32_t oid_refcnt;
};

extern char k_security_mac_children[];
extern int k_lockdown_mode_state;
extern int k_sysctl_handle_int2quad(struct sysctl_oid *, void *, int, void *);
extern void k_sysctl_register_oid(struct sysctl_oid *);

static const char g_oid_name[] = "lockdown_mode_state_public";
static const char g_oid_fmt[] = "Q";
static const char g_oid_descr[] = "Lockdown Mode state";

static struct sysctl_oid g_oid;
static int g_registered;

void lockdown_alias_register(void) {
    if (g_registered) {
        return;
    }
    g_registered = 1;
    g_oid.oid_parent = (void *)k_security_mac_children;
    g_oid.oid_link_next = (void *)0;
    g_oid.oid_number = -1;
    g_oid.oid_kind = 0x80C00004; /* RD|LOCKED|OID2|CTLTYPE_QUAD */
    g_oid.oid_arg1 = (void *)&k_lockdown_mode_state;
    g_oid.oid_arg2 = 0;
    g_oid.oid_name = g_oid_name;
    g_oid.oid_handler = (void *)k_sysctl_handle_int2quad;
    g_oid.oid_fmt = g_oid_fmt;
    g_oid.oid_descr = g_oid_descr;
    g_oid.oid_version = 1;
    g_oid.oid_refcnt = 0;
    k_sysctl_register_oid(&g_oid);
}

__asm__(
    ".text\n"
    ".align 2\n"
    ".globl tramp_lockdown_alias\n"
    "tramp_lockdown_alias:\n"
    "pacibsp\n"
    "stp x29, x30, [sp, #-0x60]!\n"
    "stp x0, x1, [sp, #0x10]\n"
    "stp x2, x3, [sp, #0x20]\n"
    "stp x4, x5, [sp, #0x30]\n"
    "stp x6, x7, [sp, #0x40]\n"
    "bl lockdown_alias_register\n"
    "ldp x0, x1, [sp, #0x10]\n"
    "ldp x2, x3, [sp, #0x20]\n"
    "ldp x4, x5, [sp, #0x30]\n"
    "ldp x6, x7, [sp, #0x40]\n"
    "ldp x29, x30, [sp], #0x60\n"
    "b k_lockdown_mode_init_body\n"
);