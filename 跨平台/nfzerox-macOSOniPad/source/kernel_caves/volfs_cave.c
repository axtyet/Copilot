/*
 * volfs_cave.c — macOS CONFIG_VOLFS (`/.vol/<dev>/<ino>[/<subpath>]`) and
 * APFS Spotlight bulk access check (`APFSIOC_BULK_ACCESS`, 0x80284a0d) for iPadOS XNU.
 *
 * iPadOS XNU compiles out:
 *   1. CONFIG_VOLFS in `_lookup()`, causing Spotlight `mds` (`_oidParentForOid`
 *      -> `getattrlist("/.vol/<dev>/<oid>")`) to fail with ENOENT.
 *   2. `_handle_bulkaccess` (`0x80284a0d`) in `_apfs_vnop_ioctl()`, returning
 *      ENOTSUP (45). SpotlightIndex's `si_init_oid64_psid` probes `0x80284a0d`
 *      and leaves the PSID volume FD at -1 when it fails, which causes every
 *      `si_oid64psid_check_sandbox` and `_si_oid64psid_fast_oid_to_path(2)`
 *      call to fail `fstatfs(-1)` with EBADF (9) — denying all `mdls`/`mdfind`
 *      results and leaving Finder's "Recents" smart folder empty.
 *
 * Kept in its own __TEXT_EXEC cave in AppleConvergedIPCBBControl page 2
 * (+0x2800..+0x3000) so `firmlink_cave.c` stays within its 0x900 gap.
 */

#include <stdint.h>

#ifndef LOOKUP_STACK_IMM
#define LOOKUP_STACK_IMM 0xb0
#endif

#ifndef APFS_IOCTL_STACK_IMM
#define APFS_IOCTL_STACK_IMM 0x50
#endif

/* struct nameidata fields. Defaults are the A12Z/A12X layout used by upstream;
 * the patcher overrides them from _nameidone for kernels with a different layout
 * (A12 23H250: cn_flags 0x154, cn_pnbuf 0x168, cn_pnlen 0x170, cn_nameptr 0x178,
 * cn_context 0x158, ni_pathlen 0x38). */
#ifndef ND_NI_PATHLEN
#define ND_NI_PATHLEN 0x148
#endif
#ifndef ND_CN_FLAGS
#define ND_CN_FLAGS 0x15c
#endif
#ifndef ND_CN_CONTEXT
#define ND_CN_CONTEXT 0x160
#endif
#ifndef ND_CN_PNBUF
#define ND_CN_PNBUF 0x170
#endif
#ifndef ND_CN_PNLEN
#define ND_CN_PNLEN 0x178
#endif
#ifndef ND_CN_NAMEPTR
#define ND_CN_NAMEPTR 0x180
#endif

#define VOLFS_STR2(x) #x
#define VOLFS_STR(x)  VOLFS_STR2(x)

extern int k_vnode_put(void *vp);
extern void *k_vnode_getparent(void *vp);
extern void *k_vnode_mount(void *vp);
extern int k_vnode_authorize(void *vp, void *dvp, uint32_t action, void *ctx);
extern int k_vnode_getattr(void *vp, void *vap, void *ctx);
extern int k_apfs_vfsop_vget(void *mp, uint64_t ino, void **vpp, void *ctx);
extern int k_vget_with_fsid(int32_t *fsid, uint64_t ino, void **vpp, void *ctx);
extern int k_build_path(void *vp, void *dvp, char *buf, int size, int *len, uint64_t *mnt_len, int flags, void *ctx);
extern char k_kheap_namei[];
extern void *k_kalloc_ext(void *heap, uint64_t size, uint32_t flags, void *owner);
extern void k_kfree_ext(void *heap, void *ptr, uint64_t size);
extern void *k_kalloc_data(uint64_t size, int flags);
extern void k_kfree_data(void *ptr, uint64_t size);
extern int k_copyin(uint64_t uaddr, void *kaddr, uint64_t len);
extern int k_copyout(const void *kaddr, uint64_t uaddr, uint64_t len);
extern int orig_lookup(void *ndp);
extern int orig_apfs_ioctl(void *ap);

static uint64_t volfs_number(const char **p) {
    uint64_t n = 0;
    while (**p >= '0' && **p <= '9')
        n = n * 10 + (uint64_t)(*(*p)++ - '0');
    return n;
}

/*
 * As vfs_getrealpath() of macOS: `/.vol/<volume>/<file number>[/<rest>]` is turned into the real path and that one is
 * looked up. So a file in a folder which the caller may not enter stays out of reach, and `..`, links and
 * `..namedfork/rsrc` behind the number work. `@` stands for the root of the volume, like 2.
 * A path which does not name a file by its number stays as it is.
 */
int fl_volfs_lookup_c(uint8_t *ndp) {
    char *pn = *(char *const *)(ndp + ND_CN_PNBUF);              /* cn_pnbuf */
    if (!pn || *(char *const *)(ndp + ND_CN_NAMEPTR) != pn + 1 || /* cn_nameptr: first name of the path */
        pn[0] != '/' || pn[1] != '.' || pn[2] != 'v' || pn[3] != 'o' || pn[4] != 'l' || pn[5] != '/')
        return orig_lookup(ndp);

    const char *s = pn + 6;
    uint64_t dev = volfs_number(&s);
    if (dev == 0 || dev > 0x7fffffffu || *s != '/')
        return orig_lookup(ndp);
    while (*s == '/') s++;
    uint64_t ino = 2;
    if (*s == '@')
        s++;
    else
        ino = volfs_number(&s);
    if (ino == 0 || (*s != '\0' && *s != '/'))
        return orig_lookup(ndp);

    int32_t fsid[2] = {(int32_t)dev, 0};
    void *ctx = *(void *const *)(ndp + ND_CN_CONTEXT);
    void *vp = 0;
    if (k_vget_with_fsid(fsid, ino, &vp, ctx) != 0 || !vp)
        return orig_lookup(ndp);

    uint32_t rest = 1;                                          /* length of the rest, with the NUL */
    while (s[rest - 1]) rest++;
    uint32_t size = 0x400;                                      /* MAXPATHLEN .. MAXLONGPATHLEN */
    int len = 0, err;
    char *buf;
    for (;;) {
        buf = k_kalloc_ext(k_kheap_namei, size, 0x8004, 0);     /* Z_NOFAIL | Z_ZERO, as in namei() */
        err = k_build_path(vp, 0, buf, (int)size, &len, 0, 0, ctx);
        if (err == 0 && (uint32_t)len - 1 + rest > size)
            err = 63;
        if ((err != 28 && err != 63) || size >= 0x2000)         /* ENOSPC, ENAMETOOLONG */
            break;
        k_kfree_ext(k_kheap_namei, buf, size);
        size *= 2;
    }
    k_vnode_put(vp);
    if (err != 0) {
        k_kfree_ext(k_kheap_namei, buf, size);
        return (err == 28 || err == 63) ? 63 : orig_lookup(ndp);
    }

    uint32_t n = (uint32_t)len - 1;                             /* len counts the NUL */
    for (uint32_t i = 0; i < rest; i++)
        buf[n + i] = s[i];
    n += rest;
    uint32_t cn_flags = *(uint32_t *)(ndp + ND_CN_FLAGS);
    if (cn_flags & 0x400u)                                      /* HASBUF: nameidone() frees the new one */
        k_kfree_ext(k_kheap_namei, pn, (uint64_t)(int64_t)*(int32_t *)(ndp + ND_CN_PNLEN));
    *(uint32_t *)(ndp + ND_CN_FLAGS) = cn_flags | 0x400u;
    *(char **)(ndp + ND_CN_PNBUF) = buf;                         /* cn_pnbuf */
    *(uint32_t *)(ndp + ND_CN_PNLEN) = size;                     /* cn_pnlen */
    while (*buf == '/') buf++, n--;
    *(char **)(ndp + ND_CN_NAMEPTR) = buf;                       /* cn_nameptr */
    *(uint32_t *)(ndp + ND_NI_PATHLEN) = n;                      /* ni_pathlen, with the NUL */
    return orig_lookup(ndp);
}

/*
 * macOS APFSIOC_BULK_ACCESS (0x80284a0d = _IOW('J', 13, 0x28)):
 * SpotlightIndex's `si_init_oid64_psid` probes this ioctl on APFS mounts and
 * uses it in `si_apfs_check_perms` to verify per-OID read/search access for
 * query & `mdls` clients. Stock iPadOS apfs.kext compiles out `_handle_bulkaccess`
 * and returns ENOTSUP (45), leaving the PSID volume FD at -1 and breaking all
 * Spotlight queries, `mdls`, and Finder "Recents".
 */
struct apfs_bulk_access_req {
    uint32_t count;        /* +0x00: 0..1024 */
    uint32_t dirmap_size;  /* +0x04: 0 or 0x10000 */
    uint64_t oids_ptr;     /* +0x08: user ptr to uint64_t[count] */
    uint64_t results_ptr;  /* +0x10: user ptr to uint8_t[count] */
    uint64_t dirmap_ptr;   /* +0x18: optional user ptr */
    uint64_t flags;        /* +0x20: low 3 bits = mode (0 -> 4=R_OK), bit 31 = extended */
};

int fl_apfs_ioctl_c(uint8_t *ap) {
    uint64_t cmd = *(const uint64_t *)(ap + 0x10);
    /* Short-circuit macOS APFSIOC_GET_FIRMLINK (_IOWR('J', 60, 1032)) before
     * iPadOS apfs_vnop_ioctl logs print_unknown_ioctl synchronously to UART
     * (~8 ms/file at 115200 baud during PackageKit rootless_apply_internal). */
    if (cmd == 0xc4084a3cULL)
        return 25; /* ENOTTY */
    if (cmd != 0x80284a0dULL)
        return orig_apfs_ioctl(ap);

    void *vp_vol = *(void *const *)(ap + 0x08);
    const struct apfs_bulk_access_req *req =
        *(const struct apfs_bulk_access_req *const *)(ap + 0x18);
    void *ctx = *(void *const *)(ap + 0x28);
    if (!vp_vol || !req)
        return 22; /* EINVAL */

    uint32_t count = req->count;
    if (count == 0u)
        return 0;
    if (count > 1024u || !req->oids_ptr || !req->results_ptr)
        return 22;
    if (req->dirmap_size != 0u && req->dirmap_ptr != 0ULL && (req->flags & 0x80000000ULL))
        return 22;

    uint32_t mode = (uint32_t)(req->flags & 7ULL);
    if (mode == 0u) mode = 4u;
    if ((req->flags & 0x80000000ULL) && mode != 4u)
        return 22;

    void *mp = k_vnode_mount(vp_vol);
    if (!mp)
        return 22;

    uint32_t action = 0u;
    if (mode & 4u) action |= 0x2u; /* KAUTH_VNODE_READ_DATA / LIST_DIRECTORY (1<<1) */
    if (mode & 2u) action |= 0x4u; /* KAUTH_VNODE_WRITE_DATA / ADD_FILE (1<<2) */
    if (mode & 1u) action |= 0x8u; /* KAUTH_VNODE_EXECUTE / SEARCH (1<<3) */

    /*
     * Optional 64 KiB Bloom-filter directory OID bitmap (dirmap_ptr / dirmap_size).
     * SpotlightIndex (`_SIPersistentIDStoreSupportsDirMap`) uses this bitmap in
     * `mds_stores` to filter `-onlyin` / `kMDQueryScopeMyFiles` (Finder Recents)
     * directory scope OIDs (`bit = dir_ino & 7`, `byte = (dir_ino >> 3) % dirmap_size`).
     * Leaving dirmap all-zero causes every subdirectory `-onlyin` query to return 0.
     */
    uint8_t *dirmap = 0;
    uint32_t dirmap_size = req->dirmap_size;
    if (dirmap_size != 0u && req->dirmap_ptr != 0ULL) {
        if (dirmap_size > 0x40000u)
            return 22; /* EINVAL */
        dirmap = (uint8_t *)k_kalloc_data((uint64_t)dirmap_size, 4 /* Z_WAITOK_ZERO */);
        if (!dirmap)
            return 12; /* ENOMEM */
    }

    uint64_t oids[32];
    uint8_t out[32];
    uint64_t va_buf[64]; /* 512 B >= sizeof(struct vnode_attr) (456 B) */
    int ret = 0;
    uint32_t off = 0u;
    while (off < count) {
        uint32_t n = count - off;
        if (n > 32u) n = 32u;
        if (k_copyin(req->oids_ptr + (uint64_t)off * 8u, oids, (uint64_t)n * 8u) != 0) {
            ret = 14; /* EFAULT */
            break;
        }

        for (uint32_t i = 0u; i < n; i++) {
            uint64_t ino = oids[i];
            if (ino == 0ULL) {
                out[i] = 2u; /* ENOENT */
                continue;
            }
            void *vp = 0;
            int err = k_apfs_vfsop_vget(mp, ino, &vp, ctx);
            if (err != 0 || !vp) {
                out[i] = (err == 13 || err == 3) ? (uint8_t)err : 2u;
                continue;
            }
            int aerr = k_vnode_authorize(vp, 0, action, ctx);
            if (aerr == 0) {
                if (dirmap) {
                    uint8_t vtype = *(const uint8_t *)((const uint8_t *)vp + 0x71);
                    if (vtype == 2u && ino != 2ULL) {
                        uint64_t bidx = (ino >> 3) % (uint64_t)dirmap_size;
                        dirmap[bidx] |= (uint8_t)(1u << (ino & 7u));
                    }
                }
                void *cur = vp;
                uint64_t cur_ino = ino;
                for (int hops = 0; hops < 32; hops++) {
                    if (cur_ino == 2ULL || cur_ino == 1ULL)
                        break;
                    /* Query on-disk APFS parent OID via VNODE_ATTR_va_parentid (1ULL<<19,
                     * offset 0xc0 = va_buf[24]) so cold vget() vnodes with v_parent==NULL
                     * still walk every ancestor directory up to root (oid==2) and populate
                     * Spotlight's dirmap bitmap identically to macOS _blkAccCheckSingleFile. */
                    uint64_t pino = 0ULL;
                    va_buf[0] = 0ULL;
                    va_buf[1] = 0x80000ULL;
                    va_buf[24] = 0ULL;
                    if (k_vnode_getattr(cur, va_buf, ctx) == 0 && (va_buf[0] & 0x80000ULL)) {
                        pino = va_buf[24];
                    }
                    void *par = 0;
                    if (pino != 0ULL && pino != 1ULL && pino != cur_ino) {
                        if (k_apfs_vfsop_vget(mp, pino, &par, ctx) != 0)
                            par = 0;
                    }
                    if (!par) {
                        par = k_vnode_getparent(cur);
                        if (par && par != cur && pino == 0ULL) {
                            va_buf[0] = 0ULL;
                            va_buf[1] = 0x20000ULL; /* VNODE_ATTR_va_fileid @ 0xb0 */
                            va_buf[22] = 0ULL;
                            if (k_vnode_getattr(par, va_buf, ctx) == 0 && (va_buf[0] & 0x20000ULL))
                                pino = va_buf[22];
                        }
                    }
                    if (!par || par == cur) {
                        if (par) k_vnode_put(par);
                        break;
                    }
                    int perr = k_vnode_authorize(par, 0, 0x8u, ctx); /* KAUTH_VNODE_SEARCH (1<<3) */
                    if (dirmap && perr == 0 && pino != 0ULL && pino != 1ULL && pino != 2ULL) {
                        uint64_t bidx = (pino >> 3) % (uint64_t)dirmap_size;
                        dirmap[bidx] |= (uint8_t)(1u << (pino & 7u));
                    }
                    k_vnode_put(cur);
                    cur = par;
                    cur_ino = pino;
                    if (perr != 0) {
                        aerr = perr;
                        break;
                    }
                }
                k_vnode_put(cur);
            } else {
                k_vnode_put(vp);
            }
            out[i] = (aerr == 0) ? 0u : 13u; /* EACCES */
        }

        if (k_copyout(out, req->results_ptr + (uint64_t)off, n) != 0) {
            ret = 14; /* EFAULT */
            break;
        }
        off += n;
    }

    if (dirmap) {
        if (ret == 0 && k_copyout(dirmap, req->dirmap_ptr, (uint64_t)dirmap_size) != 0)
            ret = 14; /* EFAULT */
        k_kfree_data(dirmap, (uint64_t)dirmap_size);
    }
    return ret;
}

__asm__(
    ".text\n"
    ".align 2\n"
    ".globl orig_lookup\n"
    "orig_lookup:\n"
    "    pacibsp\n"
    "    sub     sp, sp, #" VOLFS_STR(LOOKUP_STACK_IMM) "\n"
    "    b       k_lookup_body\n"
    ".globl orig_apfs_ioctl\n"
    "orig_apfs_ioctl:\n"
    "    pacibsp\n"
    "    sub     sp, sp, #" VOLFS_STR(APFS_IOCTL_STACK_IMM) "\n"
    "    b       k_apfs_ioctl_body\n"
);
