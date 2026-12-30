/*
 * sysv_shm_cave.c — In-kernel System V Shared Memory (#253 shmsys, #262 shmat,
 * #263 shmctl, #264 shmdt, #265 shmget) for iPadOS XNU.
 *
 * Backs every segment with a real XNU VM memory entry created via
 * mach_make_memory_entry_64(NULL, &size, 0, MAP_MEM_NAMED_CREATE|RW, &entry, NULL)
 * and maps it into callers via mach_vm_map(current_map(), ..., VM_INHERIT_SHARE),
 * matching Apple's bsd/kern/sysv_shm.c architecture so multiple processes
 * (PostgreSQL, Qt QSharedMemory, X11/MIT-SHM, GIMP, OBS, Java, Electron, DAWs)
 * share real physical pages across App Sandbox and Hardened Runtime.
 *
 * The number of attaches is not kept here but asked from the VM (shm_count): fork() hands mappings on, and a process
 * can end or start another program at any time. PostgreSQL relies on this number after a crash: as long as a worker of
 * the old server uses the segment, a second server must not start.
 *
 * Compiled with -mgeneral-regs-only -Oz via patcher/kcc.py.
 */

#include <stdint.h>

#ifndef P_PID_OFF
#define P_PID_OFF 0x60u
#endif

#define EPERM   1
#define ENOENT  2
#define ENOMEM  12
#define EACCES  13
#define EFAULT  14
#define EEXIST  17
#define EINVAL  22
#define ENOSPC  28

#define IPC_PRIVATE 0
#define IPC_CREAT   0x0200
#define IPC_EXCL    0x0400

#define IPC_RMID    0
#define IPC_SET     1
#define IPC_STAT    2

#define SHM_RDONLY  0x1000
#define SHM_RND     0x2000
#define SHM_PAGE    0x4000ULL       /* 16 KiB Apple Silicon page size */
#define SHM_MAX_SZ  (256ULL << 20)  /* 256 MiB per segment */

/* Rights for shm_allowed() */
#define IPC_R       0x0100u
#define IPC_W       0x0080u
#define IPC_M       0x1000u

#define SHM_MAX_SEGS    16u
#define SHM_MAX_REMOVED 32u

#define VM_PROT_READ         1u
#define VM_PROT_WRITE        2u
#define MAP_MEM_NAMED_CREATE 0x00020000u
#define VM_FLAGS_FIXED       0u
#define VM_FLAGS_ANYWHERE    1u
#define VM_INHERIT_SHARE     0u
#define VM_REGION_TOP_INFO   12

extern int   copyin(uint64_t uaddr, void *kaddr, uint64_t len);
extern int   copyout(const void *kaddr, uint64_t uaddr, uint64_t len);
extern void *k_current_map(void);
extern int   k_mach_make_memory_entry_64(void *target_map, uint64_t *size,
                                         uint64_t offset, uint32_t perm,
                                         void **object_handle, void *parent);
extern int   k_mach_vm_deallocate(void *map, uint64_t addr, uint64_t size);
extern void  k_ipc_port_release_send(void *port);
extern int   k_mach_vm_region(void *map, uint64_t *addr, uint64_t *size, int flavor, uint32_t *info, uint32_t *count,
                              void **object_name);
extern void *k_lck_grp_alloc_init(const char *name, const void *attr);
extern void *k_lck_mtx_alloc_init(void *grp, const void *attr);
extern void  k_lck_mtx_free(void *mtx, void *grp);
extern void  k_lck_mtx_lock(void *mtx);
extern void  k_lck_mtx_unlock(void *mtx);
extern void  k_clock_get_calendar_microtime(uint64_t *secs, uint32_t *microsecs);
extern void *k_kauth_cred_get(void);
extern int   k_kauth_cred_ismember_gid(void *cred, uint32_t gid, int *result);

struct shm_seg {
    void    *mem_entry; /* 0: free */
    uint64_t segsz;
    uint64_t rounded;
    uint64_t atime;
    uint64_t dtime;
    uint64_t ctime;
    int32_t  key;
    uint32_t uid;
    uint32_t gid;
    uint32_t cuid;
    uint32_t cgid;
    int32_t  cpid;
    int32_t  lpid;
    uint32_t obj_id;    /* the VM's number of the memory object */
    uint16_t mode;
    uint16_t seq;
};

static void *g_shm_mtx;
static struct shm_seg g_shm_segs[SHM_MAX_SEGS];
/* Removed segments are only known to those who still have them attached. shmdt() has to know them. */
static struct {
    uint32_t obj_id;
    uint32_t size;
} g_shm_removed[SHM_MAX_REMOVED];
static uint32_t g_shm_next_removed;
static const char k_shm_name[] = "sysvshm";

__attribute__((noinline)) static void shm_lock(void) {
    void *mtx = __atomic_load_n(&g_shm_mtx, __ATOMIC_ACQUIRE);
    if (!mtx) {
        void *grp = k_lck_grp_alloc_init(k_shm_name, (const void *)0);
        void *mine = k_lck_mtx_alloc_init(grp, (const void *)0);
        if (__atomic_compare_exchange_n(&g_shm_mtx, &mtx, mine, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
            mtx = mine;
        } else {
            k_lck_mtx_free(mine, grp); /* another thread was faster, mtx is its mutex */
        }
    }
    k_lck_mtx_lock(mtx);
}

static void shm_unlock(void) { k_lck_mtx_unlock(g_shm_mtx); }

static uint64_t now_sec(void) {
    uint64_t sec = 0u;
    uint32_t usec = 0u;
    k_clock_get_calendar_microtime(&sec, &usec);
    return sec;
}

static inline int32_t shm_cur_pid(void *p) {
    return p ? *(const int32_t *)((const uint8_t *)p + P_PID_OFF) : 0;
}

/* The lock is held in all functions from here to the system calls */

static int32_t seg_id(const struct shm_seg *s) {
    return (int32_t)(((uint32_t)s->seq << 16) | (uint32_t)(s - g_shm_segs));
}

static struct shm_seg *shm_find(int32_t shmid) {
    uint32_t i = (uint32_t)shmid & 0xffffu;
    if (shmid < 0 || i >= SHM_MAX_SEGS) return (struct shm_seg *)0;
    struct shm_seg *s = &g_shm_segs[i];
    return (s->mem_entry && seg_id(s) == shmid) ? s : (struct shm_seg *)0;
}

/* ipcperm(): 0 if the caller may do this */
static int shm_allowed(const struct shm_seg *s, uint32_t want) {
    void *cred = k_kauth_cred_get();
    uint32_t uid = *(const uint32_t *)((const uint8_t *)cred + 0x18u);
    if (uid == 0u) return 0;
    if (uid == s->uid || uid == s->cuid) return ((want & IPC_M) || (want & s->mode) == want) ? 0 : EACCES;
    if (want & IPC_M) return EPERM;
    int member = 0;
    uint32_t have = (uint32_t)s->mode << 6; /* others */
    if ((!k_kauth_cred_ismember_gid(cred, s->gid, &member) && member) ||
        (!k_kauth_cred_ismember_gid(cred, s->cgid, &member) && member)) {
        have = (uint32_t)s->mode << 3;
    }
    return (want & have) == want ? 0 : EACCES;
}

/*
 * Darwin arm64 packs narrow stack arguments (uint32_t cur_prot, max_prot, inherit)
 * at [sp+0], [sp+4], [sp+8] (verified in _mach_vm_map:
 * `ldr w10, [x29, #0x10]; ldp w9, w8, [x29, #0x14]`), whereas freestanding ELF
 * AAPCS64 pads each stack arg to 8 bytes. Call _mach_vm_map via explicit asm.
 */
__attribute__((noinline))
static int darwin_mach_vm_map(void *map, uint64_t *addr, uint64_t size,
                              uint32_t flags, void *mem_entry, uint32_t prot) {
    register void     *r0 __asm__("x0") = map;
    register uint64_t *r1 __asm__("x1") = addr;
    register uint64_t  r2 __asm__("x2") = size;
    register uint64_t  r3 __asm__("x3") = 0;
    register uint32_t  r4 __asm__("w4") = flags;
    register void     *r5 __asm__("x5") = mem_entry;
    register uint64_t  r6 __asm__("x6") = 0;
    register uint32_t  r7 __asm__("w7") = 0; /* copy = FALSE (shared) */
    register uint32_t  r9 __asm__("w9") = prot;
    int ret;
    __asm__ volatile(
        "sub  sp, sp, #16\n"
        "stp  %w9, %w9, [sp, #0]\n"  /* cur_prot, max_prot */
        "str  wzr, [sp, #8]\n"       /* VM_INHERIT_SHARE = 0 */
        "bl   k_mach_vm_map\n"
        "add  sp, sp, #16\n"
        "mov  %w0, w0\n"
        : "=r"(ret), "+r"(r0), "+r"(r1), "+r"(r2), "+r"(r3),
          "+r"(r4), "+r"(r5), "+r"(r6), "+r"(r7)
        : "r"(r9)
        : "x8", "x10", "x11", "x12", "x13", "x14", "x15",
          "x16", "x17", "x30", "cc", "memory"
    );
    return ret;
}

/* The mapping at addr of the caller: the number of its memory object and how many references that has. 0 if none begins
 * there. */
static uint32_t shm_region(void *map, uint64_t addr, uint32_t *obj_id) {
    uint64_t at = addr, size = 0;
    uint32_t info[5] = {0u, 0u, 0u, 0u, 0u}; /* vm_region_top_info: obj_id, ref_count, ... */
    uint32_t count = 5u;
    void *name = (void *)0;
    if (k_mach_vm_region(map, &at, &size, VM_REGION_TOP_INFO, info, &count, &name) != 0 || at != addr) return 0u;
    *obj_id = info[0];
    return info[1];
}

/* shm_nattch: how often the segment is mapped in all processes */
static uint32_t shm_count(const struct shm_seg *s) {
    void *map = k_current_map();
    uint64_t addr = 0;
    uint32_t obj_id, refs;
    if (darwin_mach_vm_map(map, &addr, s->rounded, VM_FLAGS_ANYWHERE, s->mem_entry, VM_PROT_READ) != 0) return 1u;
    refs = shm_region(map, addr, &obj_id);
    (void)k_mach_vm_deallocate(map, addr, s->rounded);
    return refs > 2u ? refs - 2u : 0u; /* without the memory entry and the mapping made here */
}

/* #265 shmget(key_t key, size_t size, int shmflg) */
int cave_shmget(void *p, void *uap, int32_t *retval) {
    const uint64_t *args = (const uint64_t *)uap;
    int32_t  key    = (int32_t)args[0];
    uint64_t size   = args[1];
    int32_t  shmflg = (int32_t)args[2];
    int err = 0;

    shm_lock();
    struct shm_seg *s = (struct shm_seg *)0, *unused = (struct shm_seg *)0;
    for (uint32_t i = 0; i < SHM_MAX_SEGS; i++) {
        struct shm_seg *c = &g_shm_segs[i];
        if (!c->mem_entry) {
            if (!unused) unused = c;
        } else if (key != IPC_PRIVATE && c->key == key) {
            s = c;
            break;
        }
    }
    if (s) {
        err = shm_allowed(s, (uint32_t)shmflg & 0700u);
        if (!err && size > s->segsz) err = EINVAL;
        if (!err && (shmflg & (IPC_CREAT | IPC_EXCL)) == (IPC_CREAT | IPC_EXCL)) err = EEXIST;
    } else if (key != IPC_PRIVATE && !(shmflg & IPC_CREAT)) {
        err = ENOENT;
    } else if (size == 0 || size > SHM_MAX_SZ) {
        err = EINVAL;
    } else if (!unused) {
        err = ENOSPC;
    } else {
        uint64_t rounded = (size + (SHM_PAGE - 1ULL)) & ~(SHM_PAGE - 1ULL);
        uint64_t req_sz = rounded;
        void *mem_entry = (void *)0;
        int kr = k_mach_make_memory_entry_64(
            (void *)0, &req_sz, 0ULL,
            MAP_MEM_NAMED_CREATE | VM_PROT_READ | VM_PROT_WRITE,
            &mem_entry, (void *)0);
        if (kr != 0 || !mem_entry) {
            err = ENOMEM;
        } else {
            const uint8_t *cr = (const uint8_t *)k_kauth_cred_get();
            s = unused;
            s->seq = (uint16_t)((s->seq + 1u) & 0x7fffu);
            if (s->seq == 0u) s->seq = 1u;
            s->mode = (uint16_t)(shmflg & 0777);
            s->key = key;
            s->uid = s->cuid = *(const uint32_t *)(cr + 0x18);
            s->gid = s->cgid = *(const uint32_t *)(cr + 0x28);
            s->cpid = shm_cur_pid(p);
            s->lpid = 0;
            s->segsz = size;
            s->rounded = rounded;
            s->atime = s->dtime = 0u;
            s->ctime = now_sec();
            s->obj_id = 0u;
            s->mem_entry = mem_entry;
        }
    }
    if (!err) retval[0] = seg_id(s);
    shm_unlock();
    return err;
}

/* #262 shmat(int shmid, const void *shmaddr, int shmflg) -> rtype=4 (u64 addr) */
int cave_shmat(void *p, void *uap, int32_t *retval) {
    const uint64_t *args = (const uint64_t *)uap;
    int32_t  shmid   = (int32_t)args[0];
    uint64_t shmaddr = args[1];
    int32_t  shmflg  = (int32_t)args[2];

    uint32_t flags = VM_FLAGS_ANYWHERE;
    uint64_t addr = 0;
    if (shmaddr != 0) {
        if (shmflg & SHM_RND) {
            shmaddr &= ~(SHM_PAGE - 1ULL);
        } else if (shmaddr & (SHM_PAGE - 1ULL)) {
            return EINVAL;
        }
        addr = shmaddr;
        flags = VM_FLAGS_FIXED;
    }

    shm_lock();
    struct shm_seg *s = shm_find(shmid);
    int err = s ? shm_allowed(s, (shmflg & SHM_RDONLY) ? IPC_R : IPC_R | IPC_W) : EINVAL;
    if (!err) {
        uint32_t prot = (shmflg & SHM_RDONLY) ? VM_PROT_READ : (VM_PROT_READ | VM_PROT_WRITE);
        void *map = k_current_map();
        int kr = darwin_mach_vm_map(map, &addr, s->rounded, flags, s->mem_entry, prot);
        if (kr != 0) {
            err = (kr == 3) ? ENOMEM : EINVAL;
        } else {
            (void)shm_region(map, addr, &s->obj_id);
            s->lpid = shm_cur_pid(p);
            s->atime = now_sec();
            *(uint64_t *)retval = addr;
        }
    }
    shm_unlock();
    return err;
}

/* #264 shmdt(const void *shmaddr) */
int cave_shmdt(void *p, void *uap, int32_t *retval) {
    uint64_t shmaddr = *(const uint64_t *)uap;
    void *map = k_current_map();
    uint32_t obj_id = 0u;
    uint64_t size = 0;

    shm_lock();
    if (shm_region(map, shmaddr, &obj_id) != 0u && obj_id != 0u) {
        for (uint32_t i = 0; i < SHM_MAX_SEGS; i++) {
            struct shm_seg *s = &g_shm_segs[i];
            if (s->mem_entry && s->obj_id == obj_id) {
                size = s->rounded;
                s->lpid = shm_cur_pid(p);
                s->dtime = now_sec();
            }
        }
        for (uint32_t i = 0; i < SHM_MAX_REMOVED && size == 0; i++) {
            if (g_shm_removed[i].obj_id == obj_id) size = g_shm_removed[i].size;
        }
    }
    if (size) (void)k_mach_vm_deallocate(map, shmaddr, size);
    shm_unlock();
    retval[0] = 0;
    return size ? 0 : EINVAL;
}

/* #263 shmctl(int shmid, int cmd, struct shmid_ds *buf) */
int cave_shmctl(void *p, void *uap, int32_t *retval) {
    (void)p;
    const uint64_t *args = (const uint64_t *)uap;
    int32_t  shmid = (int32_t)args[0];
    int32_t  cmd   = (int32_t)args[1];
    uint64_t ubuf  = args[2];
    /* Exact Darwin arm64e struct shmid_ds (76 bytes = 19 x uint32_t). */
    uint32_t ds[19];

    shm_lock();
    struct shm_seg *s = shm_find(shmid);
    int err = (s && cmd >= IPC_RMID && cmd <= IPC_STAT) ? shm_allowed(s, cmd == IPC_STAT ? IPC_R : IPC_M) : EINVAL;
    if (err) {
        /* nothing to do */
    } else if (cmd == IPC_RMID) {
        /* The memory lives on until the last process that has it attached is gone */
        if (s->obj_id != 0u) {
            uint32_t i = 0;
            /* The VM uses the number of a freed object again: an older entry with this one is out of date */
            while (i < SHM_MAX_REMOVED && g_shm_removed[i].obj_id != s->obj_id) i++;
            if (i == SHM_MAX_REMOVED) i = g_shm_next_removed++ % SHM_MAX_REMOVED;
            g_shm_removed[i].obj_id = s->obj_id;
            g_shm_removed[i].size = (uint32_t)s->rounded;
        }
        k_ipc_port_release_send(s->mem_entry);
        s->mem_entry = (void *)0;
    } else if (cmd == IPC_SET) {
        err = copyin(ubuf, ds, sizeof(ds));
        if (!err) {
            s->uid = ds[0];
            s->gid = ds[1];
            s->mode = (uint16_t)(ds[4] & 0777u);
            s->ctime = now_sec();
        }
    } else {
        for (int i = 0; i < 19; i++) ds[i] = 0;
        ds[0]  = s->uid;
        ds[1]  = s->gid;
        ds[2]  = s->cuid;
        ds[3]  = s->cgid;
        ds[4]  = (uint32_t)s->mode | ((uint32_t)s->seq << 16);
        ds[5]  = (uint32_t)s->key;
        ds[6]  = (uint32_t)(s->segsz & 0xffffffffULL);
        ds[7]  = (uint32_t)(s->segsz >> 32);
        ds[8]  = (uint32_t)s->lpid;
        ds[9]  = (uint32_t)s->cpid;
        ds[10] = shm_count(s) & 0xffffu; /* shmatt_t, 16 bits */
        ds[11] = (uint32_t)s->atime;
        ds[12] = (uint32_t)(s->atime >> 32);
        ds[13] = (uint32_t)s->dtime;
        ds[14] = (uint32_t)(s->dtime >> 32);
        ds[15] = (uint32_t)s->ctime;
        ds[16] = (uint32_t)(s->ctime >> 32);
        err = copyout(ds, ubuf, sizeof(ds));
    }
    shm_unlock();
    if (!err) retval[0] = 0;
    return err;
}

/* #253 shmsys(int which, int a2, int a3, int a4) */
int cave_shmsys(void *p, void *uap, int32_t *retval) {
    uint32_t which = *(const uint32_t *)uap;
    void *sub = (uint8_t *)uap + 8;
    if (which == 0u) return cave_shmat(p, sub, retval);
    if (which == 1u) return cave_shmctl(p, sub, retval);
    if (which == 2u) return cave_shmdt(p, sub, retval);
    if (which == 3u) return cave_shmget(p, sub, retval);
    return EINVAL;
}
