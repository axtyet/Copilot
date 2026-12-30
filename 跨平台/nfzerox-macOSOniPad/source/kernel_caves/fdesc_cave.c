/*
 * fdesc_cave.c — /dev/fd, /dev/stdin, /dev/stdout and /dev/stderr as on macOS
 *
 * iPadOS compiles FDESC out of devfs. This does what bsd/miscfs/devfs/devfs_fdesc_support.c does on macOS:
 *   - /dev/fd is a folder that shows the open descriptors of the process that looks at it. /dev/fd/N exists while N is
 *     open, and N has no upper limit.
 *   - stat("/dev/fd/N") describes what is open there (file, pipe, socket) with the rights of the descriptor. Programs
 *     decide by it what to do with their input: "test -f /dev/stdin", "test -p /dev/stdin", cp, tar, Python.
 *   - open("/dev/fd/N") duplicates the descriptor. open1() does it when the node's open returns ENODEV.
 *
 * macOS has a devfs node type of its own for the folder (DEV_DEVFD). This kernel does not know it, so the folder is an
 * ordinary one, and six entries of the devfs operation table come here first (cave_devfs_*). That covers the copies of
 * the folder in further devfs mounts, too.
 *
 * Every lookup makes a new node for /dev/fd/N, and the node goes away with its last reference. macOS keeps them in a
 * hash table instead. The private data must be a struct fdescnode: mac_vnode_label_associate() reads the descriptor
 * number from it (the code for VT_FDESC is in the iPadOS kernel).
 *
 * Compiled with -mgeneral-regs-only -Oz.
 */

#include <stdint.h>

#ifndef UU_DUPFD_OFF
#define UU_DUPFD_OFF 0u         /* thread -> uthread.uu_dupfd, taken from open1() */
#endif
#ifndef P_FD_NFILES_OFF
#define P_FD_NFILES_OFF 0xe4u   /* proc -> p_fd.fd_nfiles, taken from fp_lookup() */
#endif

#define ENOENT  2
#define EBADF   9
#define ENOMEM  12
#define ENODEV  19
#define EINVAL  22
#define ENOTSUP 45

#define Z_ZERO  4u

#define DEV_DIR  0
#define DEV_SLNK 3

#define VNON   0
#define VDIR   2
#define VSOCK  6
#define VFIFO  7
#define VT_FDESC 7

#define VNFS_NOCACHE   1u
#define VNFS_CANTCACHE 2u

#define DTYPE_VNODE  1u
#define DTYPE_SOCKET 2u
#define DTYPE_PIPE   6u

#define FREAD  0x00000001u
#define FWRITE 0x00000002u
#define O_EXEC 0x40000000u

#define MAKEENTRY  0x00004000u
#define OP_MOUNT   1u
#define OP_UNMOUNT 2u
#define OP_SETATTR 17u

#define KAUTH_VNODE_READ_ATTRIBUTES (1u << 7)
#define KAUTH_VNODE_READ_SECURITY   (1u << 11)

#define VNODE_READDIR_EXTENDED   1
#define VNODE_READDIR_REQSEEKOFF 2

#define FD_STDIN 4      /* inode number of /dev/fd/0 */
#define FD_DESC  8

#define FD_OPS   128    /* room in the operation table; the kernel has 63 operations */

/* ------------------------------------------------------------------ kernel structures (only what is used here) */

struct fdescnode {      /* bsd/miscfs/devfs/fdesc.h */
    void    *hash_next, *hash_prev;
    uint8_t *vp;
    int32_t  type;
    int32_t  fd;        /* +0x1c */
    void    *link;
    int32_t  ix;
};

struct componentname {
    uint32_t    nameiop, flags;
    void       *context;
    uint8_t    *ndp;
    char       *pnbuf;
    int32_t     pnlen;
    const char *nameptr;
    int32_t     namelen;
};

struct vnode_fsparam {
    void     *mp;
    int32_t   vtype;
    const char *str;
    void     *dvp;
    void     *fsnode;
    void     *vops;
    int32_t   markroot, marksystem;
    uint32_t  rdev;
    int64_t   filesize;
    void     *cnp;
    uint32_t  flags;
};

struct timespec { int64_t sec, nsec; };

struct vnode_attr {
    uint64_t supported, active;
    int32_t  vaflags;
    uint32_t rdev;
    uint64_t nlink, total_size, total_alloc, data_size, data_alloc;
    uint32_t iosize, uid, gid;
    uint16_t mode;
    uint32_t flags;
    void    *acl;
    struct timespec create_time, access_time, modify_time, change_time, backup_time;
    uint64_t fileid, linkid, parentid;
    uint32_t fsid;
    uint64_t filerev;
    uint32_t gen, encoding;
    int32_t  type;
};

struct stat64 {
    uint32_t dev;
    uint16_t mode, nlink;
    uint64_t ino;
    uint32_t uid, gid, rdev;
    struct timespec atime, mtime, ctime, birthtime;
    int64_t  size, blocks;
    int32_t  blksize;
    uint32_t flags, gen;
    int32_t  lspare;
    int64_t  qspare[2];
};

struct dirent {
    uint32_t ino;
    uint16_t reclen;
    uint8_t  type, namlen;
    char     name[8];
};

_Static_assert(__builtin_offsetof(struct fdescnode, fd) == 0x1c, "fdescnode");
_Static_assert(__builtin_offsetof(struct componentname, nameptr) == 0x28, "componentname");
_Static_assert(sizeof(struct vnode_fsparam) == 0x58, "vnode_fsparam");
_Static_assert(__builtin_offsetof(struct vnode_attr, mode) == 0x4c, "vnode_attr");
_Static_assert(__builtin_offsetof(struct vnode_attr, access_time) == 0x70, "vnode_attr");
_Static_assert(__builtin_offsetof(struct vnode_attr, fileid) == 0xb0, "vnode_attr");
_Static_assert(__builtin_offsetof(struct vnode_attr, fsid) == 0xc8, "vnode_attr");
_Static_assert(__builtin_offsetof(struct vnode_attr, type) == 0xe0, "vnode_attr");
_Static_assert(__builtin_offsetof(struct stat64, size) == 0x60, "stat64");
_Static_assert(sizeof(struct stat64) == 0x90, "stat64");
_Static_assert(sizeof(struct dirent) == 16, "dirent");

#define V_TYPE(vp) (*(volatile uint8_t *)((vp) + 0x71))
#define V_TAG(vp)  (*(volatile uint16_t *)((vp) + 0x72))
#define V_DATA(vp) (*(uint8_t **)((vp) + 0xe0))

#define DN_TYPE(dn)   (*(const int32_t *)(dn))
#define DN_MODE(dn)   (*(uint16_t *)((dn) + 0x08))
#define DN_PARENT(dn) (*(uint8_t * volatile *)((dn) + 0x98))
#define DN_NAME(dn)   (*(const char * volatile *)((dn) + 0xa0))     /* devdirent, begins with the name */
#define DE_NODE(de)   (*(uint8_t **)((de) + 0x20))

#define NI_OP(ndp) (*(const uint32_t *)((ndp) + 0x0c))

/* Arguments of the operations */
struct lookup_args   { void *desc; uint8_t *dvp; uint8_t **vpp; struct componentname *cnp; void *ctx; };
struct readdir_args  { void *desc; uint8_t *vp; void *uio; int32_t flags; int32_t *eofflag, *numdirent; void *ctx; };
struct remove_args   { void *desc; uint8_t *dvp, *vp; };                                      /* and rmdir */
struct rename_args   { void *desc; uint8_t *fdvp, *fvp; void *fcnp; uint8_t *tdvp, *tvp; };
struct link_args     { void *desc; uint8_t *vp; };
struct open_args     { void *desc; uint8_t *vp; };                                            /* inactive, reclaim */
struct attr_args     { void *desc; uint8_t *vp; struct vnode_attr *vap; void *ctx; };
struct pathconf_args { void *desc; uint8_t *vp; int32_t name; int32_t *retval; };

extern int   devfs_lookup(struct lookup_args *ap);
extern int   devfs_readdir(struct readdir_args *ap);
extern int   devfs_vnop_remove(struct remove_args *ap);
extern int   devfs_rmdir(struct remove_args *ap);
extern int   devfs_rename(struct rename_args *ap);
extern int   devfs_link(struct link_args *ap);
extern int   vn_default_error(void);
extern int   nullop(void);

extern int   dev_add_entry(const char *name, void *parent, int type, void *typeinfo, void *proto, void *dvm,
                           uint8_t **de);
extern int   devfs_propogate(void *parent, void *de, void *event_log);
extern void  lck_mtx_lock(void *mtx);
extern void  lck_mtx_unlock(void *mtx);
extern void *k_kalloc_data(uint64_t size, uint32_t flags);
extern void  k_kfree_data(void *addr, uint64_t size);
extern void *current_proc(void);
extern void *vfs_context_proc(void *ctx);
extern int   fp_lookup(void *p, int fd, uint8_t **fp, int locked);
extern int   fp_drop(void *p, int fd, uint8_t *fp, int locked);
extern int   vnode_create_internal(uint32_t flavor, uint32_t size, void *param, uint8_t **vpp, uint32_t options);
extern void *vnode_mount(uint8_t *vp);
extern int   vnode_recycle(uint8_t *vp);
extern void  vnode_setneedinactive(uint8_t *vp);
extern int   vnode_getfromfd(void *ctx, int fd, uint8_t **vpp);
extern int   vnode_getwithref(uint8_t *vp);
extern int   vnode_put(uint8_t *vp);
extern int   vnode_authorize(uint8_t *vp, uint8_t *dvp, uint32_t action, void *ctx);
extern int   vnode_getattr(uint8_t *vp, struct vnode_attr *vap, void *ctx);
extern int   pipe_stat(void *pipe, struct stat64 *sb, int isstat64);
extern int   soo_stat(void *so, struct stat64 *sb, int isstat64);
extern int   uiomove(const void *cp, int n, void *uio);
extern int64_t uio_resid(void *uio);
extern int64_t uio_offset(void *uio);
extern void  uio_setoffset(void *uio, int64_t offset);

extern uint8_t k_dev_root_ptr[];        /* &dev_root */
extern uint8_t k_devfs_mutex[];         /* &devfs_mutex */

/* struct vnodeop_desc: the first field is the position in the operation tables */
extern const int32_t k_desc_open[], k_desc_close[], k_desc_access[], k_desc_getattr[], k_desc_setattr[], k_desc_fsync[],
                     k_desc_inactive[], k_desc_reclaim[], k_desc_pathconf[];

static uint64_t *g_fd_ops;              /* operation table of the /dev/fd/N nodes */

static inline void *auth_data(void *ptr, const uint8_t *where, uint16_t disc) {
    uint64_t ctx = ((uint64_t)(uintptr_t)where & 0x0000ffffffffffffULL) | ((uint64_t)disc << 48);

    __asm__ volatile("autda %0, %1" : "+r"(ptr) : "r"(ctx));
    return ptr;
}

/* ------------------------------------------------------------------ the folder */

/* Is this the folder "fd" directly below the root of a devfs? */
static int is_fd_folder(const uint8_t *vp) {
    const uint8_t *dn = V_DATA(vp), *parent;
    const char *name;
    int yes;

    /* The root of a devfs is its own parent. It gets nearly all lookups, and needs no lock here. */
    if (!g_fd_ops || !dn || DN_TYPE(dn) != DEV_DIR || DN_PARENT(dn) == dn)
        return 0;
    lck_mtx_lock(k_devfs_mutex);
    parent = DN_PARENT(dn);
    name = DN_NAME(dn);
    yes = parent && DN_PARENT(parent) == parent && name && name[0] == 'f' && name[1] == 'd' && name[2] == '\0';
    lck_mtx_unlock(k_devfs_mutex);
    return yes;
}

static int make_fd_node(uint8_t *dvp, int fd, uint8_t **vpp) {
    struct fdescnode *node = (struct fdescnode *)k_kalloc_data(sizeof(*node), Z_ZERO);
    struct vnode_fsparam param = { 0 };
    uint8_t *vp = (uint8_t *)0;
    int error;

    if (!node)
        return ENOMEM;
    node->fd = fd;
    node->ix = FD_DESC + fd;

    param.mp = vnode_mount(dvp);
    param.vtype = VNON;
    param.str = "fdesc";
    param.fsnode = node;
    param.vops = g_fd_ops;
    param.flags = VNFS_NOCACHE | VNFS_CANTCACHE;
    error = vnode_create_internal(0, sizeof(param), &param, &vp, 0);
    if (error) {
        k_kfree_data(node, sizeof(*node));
        return error;
    }
    node->vp = vp;
    V_TAG(vp) = VT_FDESC;
    /* The caller has a reference. This only marks the node: it is reclaimed when the last reference goes. */
    vnode_recycle(vp);
    *vpp = vp;
    return 0;
}

int cave_devfs_lookup(struct lookup_args *ap) {
    struct componentname *cnp = ap->cnp;
    const char *name = cnp->nameptr;
    void *p;
    uint8_t *fp;
    uint64_t fd = 0;
    uint32_t op;
    int i, error;

    if (!is_fd_folder(ap->dvp) ||
        (name[0] == '.' && (cnp->namelen == 1 || (cnp->namelen == 2 && name[1] == '.'))))
        return devfs_lookup(ap);

    *ap->vpp = (uint8_t *)0;
    for (i = 0; name[i] >= '0' && name[i] <= '9'; i++) {
        if (fd <= 0x7fffffffu)
            fd = fd * 10u + (uint32_t)(name[i] - '0');
    }
    if (name[i] != '\0')
        return ENOENT;          /* as on macOS, also for "3/file" */
    p = vfs_context_proc(ap->ctx);
    if (fd > 0x7fffffffu || fp_lookup(p, (int)fd, &fp, 0) != 0)
        return EBADF;
    fp_drop(p, (int)fd, fp, 0);

    op = cnp->ndp ? NI_OP(cnp->ndp) : 0u;
    if (op == OP_MOUNT || op == OP_UNMOUNT)
        return ENOTSUP;
    /* chmod, chown, utimes: work with the file itself, so that the rights of the right thing are checked */
    if (op == OP_SETATTR && vnode_getfromfd(ap->ctx, (int)fd, ap->vpp) == 0) {
        cnp->flags &= ~MAKEENTRY;
        return 0;
    }
    error = make_fd_node(ap->dvp, (int)fd, ap->vpp);
    return error;
}

int cave_devfs_readdir(struct readdir_args *ap) {
    void *uio = ap->uio, *p;
    struct dirent d;
    uint8_t *fp;
    int64_t i;
    int error = 0;

    if (!is_fd_folder(ap->vp))
        return devfs_readdir(ap);
    if (ap->flags & (VNODE_READDIR_EXTENDED | VNODE_READDIR_REQSEEKOFF))
        return EINVAL;
    if (uio_resid(uio) < (int64_t)sizeof(d))
        return EINVAL;

    p = current_proc();
    for (i = uio_offset(uio) / (int64_t)sizeof(d);
         uio_resid(uio) >= (int64_t)sizeof(d) && i >= 0 &&
         i < *(volatile int32_t *)((uint8_t *)p + P_FD_NFILES_OFF);
         i++) {
        uint32_t n = (uint32_t)i, digits = 1, v;

        if (fp_lookup(p, (int)i, &fp, 0) != 0)
            continue;           /* not open */
        fp_drop(p, (int)i, fp, 0);

        for (v = n; v >= 10u; v /= 10u)
            digits++;
        if (digits >= sizeof(d.name))
            break;
        d.ino = n + FD_STDIN;
        d.reclen = sizeof(d);
        d.type = 0;             /* DT_UNKNOWN */
        d.namlen = (uint8_t)digits;
        for (v = 0; v < sizeof(d.name); v++)
            d.name[v] = '\0';
        do {
            d.name[--digits] = (char)('0' + n % 10u);
            n /= 10u;
        } while (digits);

        error = uiomove(&d, (int)sizeof(d), uio);
        if (error)
            break;
    }
    uio_setoffset(uio, i * (int64_t)sizeof(d));
    return error;
}

/*
 * devfs takes the private data of every node in these operations for a devnode. A /dev/fd/N node has none, so root's
 * "rm /dev/fd/3" must not get there. macOS answers with ENOTSUP as well.
 */
static int is_fd_node(const uint8_t *vp) {
    return vp && V_TAG(vp) == VT_FDESC;
}

int cave_devfs_remove(struct remove_args *ap) {
    return is_fd_node(ap->vp) ? ENOTSUP : devfs_vnop_remove(ap);
}

int cave_devfs_rmdir(struct remove_args *ap) {
    return is_fd_node(ap->vp) ? ENOTSUP : devfs_rmdir(ap);
}

int cave_devfs_rename(struct rename_args *ap) {
    return (is_fd_node(ap->fvp) || is_fd_node(ap->tvp)) ? ENOTSUP : devfs_rename(ap);
}

int cave_devfs_link(struct link_args *ap) {
    return is_fd_node(ap->vp) ? ENOTSUP : devfs_link(ap);
}

/* ------------------------------------------------------------------ the nodes /dev/fd/N */

#define VP_FD(vp) (((struct fdescnode *)V_DATA(vp))->fd)

int cave_fd_open(struct open_args *ap) {
    uint8_t *thread;

    __asm__ volatile("mrs %0, tpidr_el1" : "=r"(thread));
    *(int32_t *)(thread + UU_DUPFD_OFF) = VP_FD(ap->vp);
    return ENODEV;              /* open1() calls dupfdopen() */
}

#define SET_ATTR(vap, field, bit, value) \
    do { (vap)->field = (value); (vap)->supported |= 1ULL << (bit); } while (0)

/* What is open there. The caller holds a reference on fp. */
static uint32_t fp_type(uint8_t *fp, uint32_t *flags, void **data) {
    uint8_t *fg = (uint8_t *)auth_data(*(void **)(fp + 0x10), fp + 0x10, 0x0c75u);
    uint32_t type = *(uint32_t *)auth_data(*(void **)(fg + 0x28), fg + 0x28, 0x853cu);
    void *d = *(void **)(fg + 0x38);

    if (d)
        d = auth_data(d, fg + 0x38, (uint16_t)(0x11b4u ^ type));
    *flags = *(uint32_t *)(fg + 0x10);
    *data = d;
    return type;
}

int cave_fd_getattr(struct attr_args *ap) {
    struct vnode_attr *vap = ap->vap;
    void *p = vfs_context_proc(ap->ctx), *data;
    int fd = VP_FD(ap->vp), error;
    int32_t vtype = VNON;
    uint32_t type, flags;
    uint8_t *fp;

    error = fp_lookup(p, fd, &fp, 0);
    if (error)
        return error;
    type = fp_type(fp, &flags, &data);

    if (type == DTYPE_VNODE) {
        uint8_t *vp = (uint8_t *)data;

        error = vnode_getwithref(vp);
        if (error == 0) {
            error = vnode_authorize(vp, (uint8_t *)0, KAUTH_VNODE_READ_ATTRIBUTES | KAUTH_VNODE_READ_SECURITY, ap->ctx);
            if (error == 0)
                error = vnode_getattr(vp, vap, ap->ctx);
            vtype = V_TYPE(vp);
            /* A folder that is open here could make a loop in the paths. */
            if (error == 0 && vtype == VDIR)
                vap->mode &= (uint16_t)~0111u;
            vnode_put(vp);
        }
    } else if (type == DTYPE_SOCKET || type == DTYPE_PIPE) {
        struct stat64 st;

        error = type == DTYPE_SOCKET ? soo_stat(data, &st, 1) : pipe_stat(data, &st, 1);
        if (error == 0) {
            vtype = type == DTYPE_SOCKET ? VSOCK : VFIFO;
            SET_ATTR(vap, type, 24, vtype);
            SET_ATTR(vap, mode, 9, st.mode);
            SET_ATTR(vap, nlink, 1, st.nlink);
            SET_ATTR(vap, uid, 7, st.uid);
            SET_ATTR(vap, gid, 8, st.gid);
            SET_ATTR(vap, fsid, 20, st.dev);
            SET_ATTR(vap, fileid, 17, st.ino);
            SET_ATTR(vap, data_size, 4, (uint64_t)st.size);
            SET_ATTR(vap, access_time, 13, st.atime);
            SET_ATTR(vap, modify_time, 14, st.mtime);
            SET_ATTR(vap, change_time, 15, st.ctime);
            SET_ATTR(vap, gen, 22, st.gen);
            SET_ATTR(vap, flags, 10, st.flags);
            SET_ATTR(vap, rdev, 0, st.rdev);
            SET_ATTR(vap, total_alloc, 3, (uint64_t)(st.blocks * st.blksize));
            SET_ATTR(vap, acl, 11, (void *)0);
        }
    } else {
        error = EBADF;
    }

    /* The descriptor may allow less than the file does. */
    if (error == 0 && (vap->supported & (1ULL << 9))) {
        if (!(flags & FREAD))
            vap->mode &= (uint16_t)~0444u;
        if (!(flags & FWRITE))
            vap->mode &= (uint16_t)~0222u;
        if (!(flags & O_EXEC))
            vap->mode &= (uint16_t)~0111u;
    }
    fp_drop(p, fd, fp, 0);

    if (error == 0) {
        V_TYPE(ap->vp) = (uint8_t)vtype;
        vnode_setneedinactive(ap->vp);  /* cave_fd_inactive() takes the type back */
    }
    return error;
}

/* Only for pipes and sockets, or when the file was closed meanwhile: cave_devfs_lookup() gives out the file itself. */
int cave_fd_setattr(struct attr_args *ap) {
    void *p = vfs_context_proc(ap->ctx), *data;
    int fd = VP_FD(ap->vp), error;
    uint32_t type, flags;
    uint8_t *fp;

    error = fp_lookup(p, fd, &fp, 0);
    if (error)
        return error;
    type = fp_type(fp, &flags, &data);
    fp_drop(p, fd, fp, 0);
    return (type == DTYPE_VNODE || type == DTYPE_SOCKET || type == DTYPE_PIPE) ? 0 : EBADF;
}

int cave_fd_inactive(struct open_args *ap) {
    V_TYPE(ap->vp) = VNON;      /* vgone() must not take it for a device */
    return 0;
}

int cave_fd_reclaim(struct open_args *ap) {
    uint8_t *node = V_DATA(ap->vp);

    V_DATA(ap->vp) = (uint8_t *)0;
    if (node)
        k_kfree_data(node, sizeof(struct fdescnode));
    return 0;
}

int cave_fd_pathconf(struct pathconf_args *ap) {
    int32_t value;

    switch (ap->name) {
    case 1:  value = 32767; break;      /* _PC_LINK_MAX */
    case 2:                             /* _PC_MAX_CANON */
    case 3:  value = 1024; break;       /* _PC_MAX_INPUT */
    case 6:  value = 512; break;        /* _PC_PIPE_BUF */
    case 7:  value = 200112; break;     /* _PC_CHOWN_RESTRICTED */
    case 9:  value = 0xff; break;       /* _PC_VDISABLE */
    default: return EINVAL;
    }
    *ap->retval = value;
    return 0;
}

/* ------------------------------------------------------------------ start */

static uint64_t sign_op(const void *fn) {
    uint64_t f = (uint64_t)(uintptr_t)fn;

    __asm__ volatile("pacia %0, %1" : "+r"(f) : "r"(0x307aULL));
    return f;
}

static int set_op(uint64_t *ops, const int32_t *desc, const void *fn) {
    int32_t i = *desc;

    if (i <= 0 || i >= FD_OPS)
        return 0;
    ops[i] = sign_op(fn);
    return 1;
}

static void add_node(uint8_t *root, const char *name, int type, const char *target) {
    struct { const char *name; uint64_t len; } link = { target, 4 };
    struct { uint64_t vnode, events; } events[8];
    struct { uint64_t max, used; void *entries; } log = { 8, 0, events };
    uint8_t *de = (uint8_t *)0;

    if (dev_add_entry(name, root, type, &link, (void *)0, (void *)0, &de) == 0 && de) {
        DN_MODE(DE_NODE(de)) |= 0555u;
        devfs_propogate(root, de, &log);
    }
}

/* Called once, early in the start of launchd, when /dev is there. */
void cave_fdesc_init(void) {
    uint8_t *root_de = *(uint8_t **)k_dev_root_ptr;
    uint8_t *root = root_de ? DE_NODE(root_de) : (uint8_t *)0;
    uint64_t *ops;
    int i;

    if (!root || g_fd_ops)
        return;
    ops = (uint64_t *)k_kalloc_data(FD_OPS * sizeof(uint64_t), Z_ZERO);
    if (!ops)
        return;
    for (i = 0; i < FD_OPS; i++)
        ops[i] = sign_op(vn_default_error);
    if (!(set_op(ops, k_desc_open, cave_fd_open) & set_op(ops, k_desc_close, nullop) &
          set_op(ops, k_desc_access, nullop) & set_op(ops, k_desc_getattr, cave_fd_getattr) &
          set_op(ops, k_desc_setattr, cave_fd_setattr) & set_op(ops, k_desc_fsync, nullop) &
          set_op(ops, k_desc_inactive, cave_fd_inactive) & set_op(ops, k_desc_reclaim, cave_fd_reclaim) &
          set_op(ops, k_desc_pathconf, cave_fd_pathconf))) {
        k_kfree_data(ops, FD_OPS * sizeof(uint64_t));
        return;
    }
    __atomic_store_n(&g_fd_ops, ops, __ATOMIC_RELEASE);

    lck_mtx_lock(k_devfs_mutex);
    add_node(root, "fd", DEV_DIR, (const char *)0);
    add_node(root, "stdin", DEV_SLNK, "fd/0");
    add_node(root, "stdout", DEV_SLNK, "fd/1");
    add_node(root, "stderr", DEV_SLNK, "fd/2");
    lck_mtx_unlock(k_devfs_mutex);
}
