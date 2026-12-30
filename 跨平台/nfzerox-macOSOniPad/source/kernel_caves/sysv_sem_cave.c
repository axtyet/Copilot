/*
 * sysv_sem_cave.c — In-kernel System V semaphores (#254 semctl, #255 semget, #256 semop)
 *
 * iPadOS compiles SYSV_SEM out of its kernel. This does what bsd/kern/sysv_sem.c does on macOS:
 *   - One mutex for everything. semop() waits with msleep(), which gives the mutex back and falls asleep in one step,
 *     so no wake-up is lost.
 *   - SEM_UNDO: what a process has changed is taken back when it ends (cave_sem_proc_exit, called from proc_exit).
 *   - The owner, the group and the mode of a set decide who may use it.
 * Tables and semaphores are allocated when the first set is created. PostgreSQL needs sets of 17 to 20 semaphores, one
 * set for 16 connections.
 *
 * Compiled with -mgeneral-regs-only -Oz.
 */

#include <stdint.h>

#ifndef P_PID_OFF
#define P_PID_OFF 0x60u
#endif

#define EPERM   1
#define ENOENT  2
#define EINTR   4
#define E2BIG   7
#define ENOMEM  12
#define EACCES  13
#define EEXIST  17
#define EINVAL  22
#define EFBIG   27
#define ENOSPC  28
#define ERANGE  34
#define EAGAIN  35
#define EIDRM   90

#define PCATCH  0x100
#define PZERO   22

#define IPC_PRIVATE 0
#define IPC_CREAT   001000
#define IPC_EXCL    002000
#define IPC_NOWAIT  004000
#define SEM_UNDO    010000

#define IPC_RMID    0
#define IPC_SET     1
#define IPC_STAT    2
#define GETNCNT     3
#define GETPID      4
#define GETVAL      5
#define GETALL      6
#define GETZCNT     7
#define SETVAL      8
#define SETALL      9

/* Rights for sem_allowed() */
#define IPC_R       000400u
#define IPC_W       000200u
#define IPC_M       010000u

/* rosetta_cave.c shows these numbers as kern.sysv.sem* */
#define SEM_SETS    128u
#define SEM_PER_SET 1024
#define SEM_OPS     16u
#define SEM_UNDOS   512u
#define SEM_MAX_VAL 32767

extern int   copyin(uint64_t uaddr, void *kaddr, uint64_t len);
extern int   copyout(const void *kaddr, uint64_t uaddr, uint64_t len);
extern void  bsd_wakeup(void *chan);
extern int   k_msleep(void *chan, void *mtx, int pri, const char *wmsg, const void *timeout);
extern void *k_lck_grp_alloc_init(const char *name, const void *attr);
extern void *k_lck_mtx_alloc_init(void *grp, const void *attr);
extern void  k_lck_mtx_free(void *mtx, void *grp);
extern void  k_lck_mtx_lock(void *mtx);
extern void  k_lck_mtx_unlock(void *mtx);
extern void *k_kalloc_data(uint64_t size, uint32_t flags);
extern void  k_kfree_data(void *addr, uint64_t size);
extern void  k_clock_get_calendar_microtime(uint64_t *secs, uint32_t *microsecs);
extern void *k_kauth_cred_get(void);
extern int   k_kauth_cred_ismember_gid(void *cred, uint32_t gid, int *result);
extern void  k_exit_resume(void *p); /* the call in proc_exit() that cave_sem_proc_exit() replaces */

struct sembuf_k {
    uint16_t sem_num;
    int16_t  sem_op;
    int16_t  sem_flg;
};

struct sem {
    uint16_t val;
    uint16_t ncnt;  /* waiting for a higher value */
    uint16_t zcnt;  /* waiting for zero */
    uint16_t _pad;
    int32_t  pid;   /* last one that changed it */
};

/* Never moves, its address is what semop() sleeps on */
struct sem_set {
    struct sem *sems;  /* 0: free */
    uint64_t otime;
    uint64_t ctime;
    int32_t  key;
    int32_t  nsems;
    uint32_t uid;
    uint32_t gid;
    uint32_t cuid;
    uint32_t cgid;
    uint16_t mode;
    uint16_t seq;      /* upper half of the ID */
};

/* What to add to a semaphore when the process ends. The process ID stays the same in exec. */
struct sem_undo {
    int32_t  pid;      /* 0: free */
    int32_t  id;
    uint16_t num;
    int16_t  adj;
};

struct sem_state {
    struct sem_set  sets[SEM_SETS];
    struct sem_undo undos[SEM_UNDOS];
};

static void *g_sem_mtx;
static struct sem_state *g_sem;    /* 0 until the first semget() that creates a set */
static uint32_t g_sem_undo_count;  /* read without the mutex by proc_exit */
static const char k_sem_name[] = "sysvsem";

static void zero_bytes(void *dst, uint64_t n) {
    volatile uint8_t *d = (volatile uint8_t *)dst;
    for (uint64_t i = 0; i < n; i++) d[i] = 0;
}

static uint64_t now_sec(void) {
    uint64_t sec = 0u;
    uint32_t usec = 0u;
    k_clock_get_calendar_microtime(&sec, &usec);
    return sec;
}

__attribute__((noinline)) static int sem_lock(void) {
    void *mtx = __atomic_load_n(&g_sem_mtx, __ATOMIC_ACQUIRE);
    if (!mtx) {
        void *grp = k_lck_grp_alloc_init(k_sem_name, (const void *)0);
        void *mine = grp ? k_lck_mtx_alloc_init(grp, (const void *)0) : (void *)0;
        if (!mine) return ENOMEM;
        if (__atomic_compare_exchange_n(&g_sem_mtx, &mtx, mine, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
            mtx = mine;
        } else {
            k_lck_mtx_free(mine, grp); /* another thread was faster, mtx is its mutex */
        }
    }
    k_lck_mtx_lock(mtx);
    return 0;
}

static void sem_unlock(void) { k_lck_mtx_unlock(g_sem_mtx); }

/* The lock is held in all functions from here to the system calls */

static int32_t set_id(const struct sem_set *s) {
    return (int32_t)(((uint32_t)s->seq << 16) | (uint32_t)(s - g_sem->sets));
}

static struct sem_set *set_find(int32_t id) {
    uint32_t i = (uint32_t)id & 0xffffu;
    if (!g_sem || id < 0 || i >= SEM_SETS) return (struct sem_set *)0;
    struct sem_set *s = &g_sem->sets[i];
    return (s->sems && set_id(s) == id) ? s : (struct sem_set *)0;
}

/* ipcperm(): 0 if the caller may do this */
static int sem_allowed(const struct sem_set *s, uint32_t want) {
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

static void undo_free(struct sem_undo *u) {
    u->pid = 0;
    __atomic_store_n(&g_sem_undo_count, g_sem_undo_count - 1u, __ATOMIC_RELAXED);
}

/* The value was set or the set is gone: nothing to take back any more. num < 0: all semaphores of the set */
static void undo_clear(int32_t id, int32_t num) {
    if (g_sem_undo_count == 0u) return;
    for (uint32_t i = 0; i < SEM_UNDOS; i++) {
        struct sem_undo *u = &g_sem->undos[i];
        if (u->pid != 0 && u->id == id && (num < 0 || u->num == (uint16_t)num)) undo_free(u);
    }
}

static int undo_adjust(int32_t pid, int32_t id, uint16_t num, int32_t adj) {
    struct sem_undo *unused = (struct sem_undo *)0;
    for (uint32_t i = 0; i < SEM_UNDOS; i++) {
        struct sem_undo *u = &g_sem->undos[i];
        if (u->pid == 0) {
            if (!unused) unused = u;
        } else if (u->pid == pid && u->id == id && u->num == num) {
            adj += u->adj;
            if (adj < -SEM_MAX_VAL || adj > SEM_MAX_VAL) return ERANGE;
            u->adj = (int16_t)adj;
            if (adj == 0) undo_free(u);
            return 0;
        }
    }
    if (!unused) return ENOSPC;
    unused->id = id;
    unused->num = num;
    unused->adj = (int16_t)adj;
    unused->pid = pid;
    __atomic_store_n(&g_sem_undo_count, g_sem_undo_count + 1u, __ATOMIC_RELAXED);
    return 0;
}

/* #255 semget(key_t key, int nsems, int semflg) */
int cave_semget(void *p, void *uap, int32_t *retval) {
    (void)p;
    const uint64_t *args = (const uint64_t *)uap;
    int32_t key = (int32_t)args[0];
    int32_t nsems = (int32_t)args[1];
    int32_t flg = (int32_t)args[2];
    int err = sem_lock();
    if (err) return err;

    struct sem_set *s = (struct sem_set *)0, *unused = (struct sem_set *)0;
    if (!g_sem && (key == IPC_PRIVATE || (flg & IPC_CREAT))) {
        g_sem = (struct sem_state *)k_kalloc_data(sizeof(*g_sem), 0u);
        if (!g_sem) { err = ENOMEM; goto out; }
        zero_bytes(g_sem, sizeof(*g_sem));
    }
    for (uint32_t i = 0; g_sem && i < SEM_SETS; i++) {
        struct sem_set *c = &g_sem->sets[i];
        if (!c->sems) {
            if (!unused) unused = c;
        } else if (key != IPC_PRIVATE && c->key == key) {
            s = c;
            break;
        }
    }
    if (s) {
        err = sem_allowed(s, (uint32_t)flg & 0700u);
        if (!err && (nsems < 0 || s->nsems < nsems)) err = EINVAL;
        if (!err && (flg & IPC_CREAT) && (flg & IPC_EXCL)) err = EEXIST;
    } else if (key != IPC_PRIVATE && !(flg & IPC_CREAT)) {
        err = ENOENT;
    } else if (nsems <= 0 || nsems > SEM_PER_SET) {
        err = EINVAL;
    } else if (!unused) {
        err = ENOSPC;
    } else {
        s = unused;
        s->sems = (struct sem *)k_kalloc_data((uint64_t)nsems * sizeof(struct sem), 0u);
        if (!s->sems) { err = ENOMEM; goto out; }
        zero_bytes(s->sems, (uint64_t)nsems * sizeof(struct sem));
        const uint8_t *cred = (const uint8_t *)k_kauth_cred_get();
        s->otime = 0u;
        s->ctime = now_sec();
        s->key = key;
        s->nsems = nsems;
        s->uid = s->cuid = *(const uint32_t *)(cred + 0x18u);
        s->gid = s->cgid = *(const uint32_t *)(cred + 0x28u);
        s->mode = (uint16_t)(flg & 0777);
        s->seq = (uint16_t)((s->seq + 1u) & 0x7fffu);
        if (s->seq == 0u) s->seq = 1u; /* an ID of 0 looks like "no set" to some programs */
    }
    if (!err) retval[0] = set_id(s);
out:
    sem_unlock();
    return err;
}

/* #254 semctl(int semid, int semnum, int cmd, union semun arg) */
int cave_semctl(void *p, void *uap, int32_t *retval) {
    const uint64_t *args = (const uint64_t *)uap;
    int32_t id = (int32_t)args[0];
    int32_t num = (int32_t)args[1];
    int32_t cmd = (int32_t)args[2];
    uint64_t arg = args[3];
    int32_t pid = *(const int32_t *)((const uint8_t *)p + P_PID_OFF);
    /* struct user64_semid_ds, 72 bytes: 0 uid, 1 gid, 2 cuid, 3 cgid, 4 mode | seq << 16, 5 key, 6 sem_base,
     * 7 sem_nsems, 8/9 sem_otime, 11/12 sem_ctime */
    uint32_t ds[18];
    int32_t rval = 0;
    int err = sem_lock();
    if (err) return err;

    struct sem_set *s = set_find(id);
    if (!s || cmd < IPC_RMID || cmd > SETALL) { err = EINVAL; goto out; }
    err = sem_allowed(s, (cmd == IPC_RMID || cmd == IPC_SET) ? IPC_M
                         : (cmd == SETVAL || cmd == SETALL)  ? IPC_W
                                                             : IPC_R);
    if (err) goto out;
    if (cmd != IPC_RMID && cmd != IPC_SET && cmd != IPC_STAT && cmd != GETALL && cmd != SETALL &&
        (num < 0 || num >= s->nsems)) {
        err = EINVAL;
        goto out;
    }

    switch (cmd) {
    case IPC_RMID:
        undo_clear(id, -1);
        k_kfree_data(s->sems, (uint64_t)s->nsems * sizeof(struct sem));
        s->sems = (struct sem *)0;
        bsd_wakeup(s);
        break;
    case IPC_SET:
        err = copyin(arg, ds, sizeof(ds));
        if (err) break;
        s->uid = ds[0];
        s->gid = ds[1];
        s->mode = (uint16_t)(ds[4] & 0777u);
        s->ctime = now_sec();
        break;
    case IPC_STAT:
        zero_bytes(ds, sizeof(ds));
        ds[0] = s->uid;
        ds[1] = s->gid;
        ds[2] = s->cuid;
        ds[3] = s->cgid;
        ds[4] = (uint32_t)s->mode | 01000u | ((uint32_t)s->seq << 16); /* SEM_ALLOC */
        ds[5] = (uint32_t)s->key;
        ds[7] = (uint32_t)s->nsems;
        ds[8] = (uint32_t)s->otime;
        ds[9] = (uint32_t)(s->otime >> 32);
        ds[11] = (uint32_t)s->ctime;
        ds[12] = (uint32_t)(s->ctime >> 32);
        err = copyout(ds, arg, sizeof(ds));
        break;
    case GETNCNT: rval = s->sems[num].ncnt; break;
    case GETZCNT: rval = s->sems[num].zcnt; break;
    case GETPID:  rval = s->sems[num].pid; break;
    case GETVAL:  rval = s->sems[num].val; break;
    case GETALL:
        for (int32_t i = 0; i < s->nsems && !err; i++) err = copyout(&s->sems[i].val, arg + (uint64_t)i * 2u, 2u);
        break;
    case SETVAL:
        if ((uint32_t)arg > SEM_MAX_VAL) { err = ERANGE; break; }
        s->sems[num].val = (uint16_t)arg;
        s->sems[num].pid = pid;
        undo_clear(id, num);
        bsd_wakeup(s);
        break;
    default: /* SETALL */
        for (int32_t i = 0; i < s->nsems && !err; i++) {
            uint16_t val = 0u;
            err = copyin(arg + (uint64_t)i * 2u, &val, sizeof(val));
            if (err) break;
            s->sems[i].val = val;
            s->sems[i].pid = pid;
        }
        undo_clear(id, -1);
        bsd_wakeup(s);
        break;
    }
    if (!err) retval[0] = rval;
out:
    sem_unlock();
    return err;
}

/* #256 semop(int semid, struct sembuf *sops, size_t nsops) */
int cave_semop(void *p, void *uap, int32_t *retval) {
    const uint64_t *args = (const uint64_t *)uap;
    int32_t id = (int32_t)args[0];
    uint32_t nsops = (uint32_t)args[2];
    int32_t pid = *(const int32_t *)((const uint8_t *)p + P_PID_OFF);
    struct sembuf_k ops[SEM_OPS];
    int err = sem_lock();
    if (err) return err;

    struct sem_set *s = set_find(id);
    if (!s) { err = EINVAL; goto out; }
    err = sem_allowed(s, IPC_W);
    if (err) goto out;
    if (nsops > SEM_OPS) { err = E2BIG; goto out; }
    err = copyin(args[1], ops, (uint64_t)nsops * sizeof(struct sembuf_k));
    if (err) goto out;
    for (uint32_t i = 0; i < nsops; i++) {
        if (ops[i].sem_num >= (uint32_t)s->nsems) { err = EFBIG; goto out; }
    }

    /* All operations or none of them: go back and sleep at the first one that has to wait, then start again */
    uint32_t done;
    int wake;
    for (;;) {
        struct sem *sem = (struct sem *)0;
        wake = 0;
        for (done = 0; done < nsops; done++) {
            int32_t op = ops[done].sem_op;
            sem = &s->sems[ops[done].sem_num];
            int32_t val = (int32_t)sem->val + op;
            if (op == 0 ? sem->val != 0u : val < 0) break;
            if (val > SEM_MAX_VAL) { err = ERANGE; break; }
            sem->val = (uint16_t)val;
            if ((op > 0 && sem->ncnt != 0u) || (op < 0 && val == 0 && sem->zcnt != 0u)) wake = 1;
        }
        if (done == nsops) break;
        for (uint32_t i = 0; i < done; i++) {
            struct sem *b = &s->sems[ops[i].sem_num];
            b->val = (uint16_t)((int32_t)b->val - ops[i].sem_op);
        }
        if (err) goto out;
        if (ops[done].sem_flg & IPC_NOWAIT) { err = EAGAIN; goto out; }

        if (ops[done].sem_op == 0) sem->zcnt++;
        else sem->ncnt++;
        err = k_msleep(s, g_sem_mtx, PCATCH | (PZERO - 4), k_sem_name, (const void *)0) ? EINTR : 0;
        if (!s->sems || set_id(s) != id) { /* removed while we slept */
            if (!err) err = EIDRM;
            goto out;
        }
        if (ops[done].sem_op == 0) sem->zcnt--;
        else sem->ncnt--;
        if (err) goto out;
    }

    for (uint32_t i = 0; i < nsops; i++) {
        if (!(ops[i].sem_flg & SEM_UNDO) || ops[i].sem_op == 0) continue;
        err = undo_adjust(pid, id, ops[i].sem_num, -(int32_t)ops[i].sem_op);
        if (!err) continue;
        /* No room to remember it: take everything back, last one first */
        while (i-- != 0u) {
            if ((ops[i].sem_flg & SEM_UNDO) && ops[i].sem_op != 0)
                (void)undo_adjust(pid, id, ops[i].sem_num, ops[i].sem_op);
        }
        for (i = 0; i < nsops; i++) {
            struct sem *b = &s->sems[ops[i].sem_num];
            b->val = (uint16_t)((int32_t)b->val - ops[i].sem_op);
        }
        goto out;
    }

    for (uint32_t i = 0; i < nsops; i++) s->sems[ops[i].sem_num].pid = pid;
    s->otime = now_sec();
    if (wake) bsd_wakeup(s);
    retval[0] = 0;
out:
    sem_unlock();
    return err;
}

/* semexit(): called for every process that ends */
void cave_sem_proc_exit(void *p) {
    if (__atomic_load_n(&g_sem_undo_count, __ATOMIC_RELAXED) != 0u && sem_lock() == 0) {
        int32_t pid = *(const int32_t *)((const uint8_t *)p + P_PID_OFF);
        for (uint32_t i = 0; i < SEM_UNDOS; i++) {
            struct sem_undo *u = &g_sem->undos[i];
            if (u->pid != pid) continue;
            struct sem_set *s = set_find(u->id);
            if (s && u->num < (uint32_t)s->nsems) {
                int32_t val = (int32_t)s->sems[u->num].val + u->adj;
                s->sems[u->num].val = (uint16_t)(val < 0 ? 0 : val > SEM_MAX_VAL ? SEM_MAX_VAL : val);
                bsd_wakeup(s);
            }
            undo_free(u);
        }
        sem_unlock();
    }
    k_exit_resume(p);
}
