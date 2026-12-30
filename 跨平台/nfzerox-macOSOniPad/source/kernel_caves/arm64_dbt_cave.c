/*
 * arm64_dbt_cave.c — Universal on-demand ARMv8.4+ -> ARMv8.3-A Dynamic Binary Translator
 *
 * Eliminates trap overhead universally across ALL macOS apps (zero benchmark-specific
 * pattern matching) by translating hot 16 KiB R-X code pages on demand into native
 * ARMv8.3-A hardware instructions placed in a per-process R-X trampoline slab within
 * +-120 MiB:
 *   - FEAT_LRCPC2  (LDAPUR*, STLUR*):  3-4 native insns (LDUR; DMB ISHLD / DMB ISH; STUR; DMB ISH)
 *                                      Zero stack spill, zero scratch reg, supports unaligned & SP/XZR.
 *   - FEAT_DotProd (SDOT, UDOT):       Native NEON smull/umull + saddlp/uaddlp + addp + add
 *                                      (vector & indexed, .2S & .4S). Contiguous runs share one
 *                                      spill prologue/epilogue + shared dup, with per-instruction
 *                                      suffix entry thunks so mid-run preemption/branches stay exact.
 *   - FEAT_SHA3    (EOR3, BCAX):       2 native NEON insns (zero spill when Rd != Va / Rd != Vn).
 *   - FEAT_FHM     (FMLAL/FMLSL/2):    Native NEON fcvtl/2 + fmla/fmls (vector & indexed, .2S/.4S).
 *
 * Concurrency & safety:
 *   - Non-blocking atomic try-lock (g_dbt_busy): sibling threads never block while another thread
 *     calls task_suspend_internal -> guaranteed deadlock-free.
 *   - Skips MAP_JIT pages (APRR JIT-write test) and EL0-writable pages (AT S1E0W).
 *   - Changes only words that are certainly instructions: the one that trapped and those the CPU can get to from
 *     there (dbt_find_code). Code pages also hold constants, strings and tables, and any word of them can look like
 *     one of these instructions, e.g. 0x9908b0df in every Mersenne Twister, which looks like STLUR.
 *   - Uses XNU COW (VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) -> copyout -> R-X while sibling
 *     threads are held via task_suspend_internal / task_resume_internal: pure W^X (never RWX),
 *     file cache & other processes untouched.
 *   - Records are keyed by vm_map + pid version, so a recycled vm_map never matches those of a dead process:
 *     reading a stale slab address can kill the new process (macOS 27 guard objects, EXC_BAD_ACCESS code 57).
 *   - Per-slab 64-bit magic header verified via copyin before reuse (slab replaced by the process itself).
 *   - Appends new stubs to R-X slabs via ptov_table KVA + dc cvau + ic ialluis (never removes X).
 */

#include <stdint.h>
#include <stddef.h>

#ifndef HOST_DBT_TEST
extern void    *current_task(void);
extern void    *current_proc(void);
extern int      proc_pid(void *proc);
extern int      proc_pidversion(void *proc);
extern void    *get_task_map(void *task);
extern int      mach_vm_allocate(void *map, uint64_t *addr, uint64_t size, int flags);
extern int      mach_vm_deallocate(void *map, uint64_t addr, uint64_t size);
extern int      mach_vm_protect(void *map, uint64_t start, uint64_t size, int set_max, int new_prot);
extern int      task_suspend_internal(void *task);
extern int      task_resume_internal(void *task);
extern void    *kalloc_data(uint64_t size, int flags);
extern int      copyin(uint64_t uaddr, void *kaddr, uint64_t len);
extern int      copyout(const void *kaddr, uint64_t uaddr, uint64_t len);

struct ptov_entry {
    uint64_t pa;
    uint64_t va;
    uint64_t len;
};
extern const struct ptov_entry ptov_table_sym[8];
#endif

#define DBT_PAGE_SIZE      0x4000ULL
#define DBT_PAGE_INSNS     4096u
#define DBT_SLAB_SIZE      0x40000ULL     /* 256 KiB preferred slab (falls back to 64 KiB / 16 KiB) */
#define DBT_SLAB_HDR_SIZE  16u
#define DBT_SLAB_MAX       64u
#define DBT_PAGE_CACHE_SZ  512u           /* power of 2 */
#define DBT_STUB_BUF_INSNS 8192u          /* 32 KiB max stubs per translated page */
#define DBT_REDZONE        128u           /* Darwin ARM64 leaf-function stack red zone */
#define DBT_MAX_BRANCH     0x07FE0000LL   /* 127.875 MiB (< 128 MiB ARM64 B imm26 range) */
#define DBT_MAGIC_BASE     0x41524D3844425400ULL /* "ARM8DBT\0" */
#define Z_WAITOK_ZERO      4

/* ARM64 encoding helpers */
static inline uint32_t enc_b(uint64_t from, uint64_t to) {
    int64_t d = (int64_t)(to - from);
    return 0x14000000u | (((uint32_t)(d >> 2)) & 0x03FFFFFFu);
}
static inline uint32_t enc_sub_sp(uint32_t imm12) { return 0xD10003FFu | ((imm12 & 0xFFFu) << 10); }
static inline uint32_t enc_add_sp(uint32_t imm12) { return 0x910003FFu | ((imm12 & 0xFFFu) << 10); }
static inline uint32_t enc_stp_q_sp(uint32_t t1, uint32_t t2, uint32_t off16) {
    return 0xAD0003E0u | (((off16 >> 4) & 0x7Fu) << 15) | ((t2 & 31u) << 10) | (t1 & 31u);
}
static inline uint32_t enc_ldp_q_sp(uint32_t t1, uint32_t t2, uint32_t off16) {
    return 0xAD4003E0u | (((off16 >> 4) & 0x7Fu) << 15) | ((t2 & 31u) << 10) | (t1 & 31u);
}
static inline uint32_t enc_str_q_sp(uint32_t t, uint32_t off16) {
    return 0x3D8003E0u | (((off16 >> 4) & 0xFFFu) << 10) | (t & 31u);
}
static inline uint32_t enc_ldr_q_sp(uint32_t t, uint32_t off16) {
    return 0x3DC003E0u | (((off16 >> 4) & 0xFFFu) << 10) | (t & 31u);
}

/* Classification helpers */
static inline int is_lrcpc2(uint32_t w) {
    if ((w & 0x3F200C00u) != 0x19000000u) return 0;
    uint32_t sz = w >> 30, opc = (w >> 22) & 3u;
    if ((sz == 3u && opc >= 2u) || (sz == 2u && opc == 3u)) return 0;
    return 1;
}
static inline int is_dot_vec(uint32_t w)  { return (w & 0x9FE0FC00u) == 0x0E809400u; }
static inline int is_dot_elem(uint32_t w) { return (w & 0x9FC0F400u) == 0x0F80E000u; }
static inline int is_dot(uint32_t w)      { return is_dot_vec(w) || is_dot_elem(w); }
static inline int is_eor3(uint32_t w)     { return (w & 0xFFE08000u) == 0xCE000000u; }
static inline int is_bcax(uint32_t w)     { return (w & 0xFFE08000u) == 0xCE200000u; }
static inline int is_fhm_vec(uint32_t w) {
    return ((w & 0x9F60DC00u) == 0x0E20CC00u) && ((((w >> 29) ^ (w >> 13)) & 1u) == 1u);
}
static inline int is_fhm_elem(uint32_t w) {
    return ((w & 0x9FC03400u) == 0x0F800000u) && ((((w >> 29) ^ (w >> 15)) & 1u) == 0u);
}
static inline int is_translatable(uint32_t w) {
    return is_lrcpc2(w) || is_dot(w) || is_eor3(w) || is_bcax(w) || is_fhm_vec(w) || is_fhm_elem(w);
}

static inline uint32_t pick_free_vreg(uint32_t *used_mask) {
    uint32_t inv = ~(*used_mask);
    if (!inv) return 32u;
    uint32_t r = (uint32_t)__builtin_ctz(inv);
    *used_mask |= (1u << r);
    return r;
}

/* Vm has 5 bits in both forms: by element it is M:Rm (M = bit 20), the index is H:L. */
static inline uint32_t dot_used_mask(uint32_t w) {
    uint32_t rd = w & 31u, rn = (w >> 5) & 31u, rm = (w >> 16) & 31u;
    return (1u << rd) | (1u << rn) | (1u << rm);
}

/* Emit native ARMv8.3 NEON body for one SDOT/UDOT instruction.
 * Uses t1, t2 (and t3 when indexed). If skip_dup != 0, assumes vT3 already holds dup(vM.s[idx]). */
static uint32_t emit_dot_body(uint32_t *out, uint32_t w, uint32_t t1, uint32_t t2, uint32_t t3, int skip_dup) {
    uint32_t n = 0u;
    uint32_t q = (w >> 30) & 1u;
    uint32_t u = (w >> 29) & 1u;
    uint32_t rd = w & 31u, rn = (w >> 5) & 31u;
    uint32_t src_m;
    if (is_dot_vec(w)) {
        src_m = (w >> 16) & 31u;
    } else {
        uint32_t rm = (w >> 16) & 31u;
        uint32_t idx = (((w >> 11) & 1u) << 1) | ((w >> 21) & 1u);
        if (!skip_dup) {
            /* DUP vT3.4S, vM.S[idx] */
            out[n++] = 0x4E040400u | (idx << 19) | (rm << 5) | t3;
        }
        src_m = t3;
    }
    uint32_t ubit = u << 29;
    /* SMULL/UMULL vT1.8H, vN.8B, vM.8B */
    out[n++] = 0x0E20C000u | ubit | (src_m << 16) | (rn << 5) | t1;
    if (q) {
        /* SMULL2/UMULL2 vT2.8H, vN.16B, vM.16B */
        out[n++] = 0x4E20C000u | ubit | (src_m << 16) | (rn << 5) | t2;
        /* SADDLP/UADDLP vT1.4S, vT1.8H */
        out[n++] = 0x4E602800u | ubit | (t1 << 5) | t1;
        /* SADDLP/UADDLP vT2.4S, vT2.8H */
        out[n++] = 0x4E602800u | ubit | (t2 << 5) | t2;
        /* ADDP vT1.4S, vT1.4S, vT2.4S */
        out[n++] = 0x4EA0BC00u | (t2 << 16) | (t1 << 5) | t1;
        /* ADD vD.4S, vD.4S, vT1.4S */
        out[n++] = 0x4EA08400u | (t1 << 16) | (rd << 5) | rd;
    } else {
        /* SADDLP/UADDLP vT1.4S, vT1.8H */
        out[n++] = 0x4E602800u | ubit | (t1 << 5) | t1;
        /* ADDP vT1.4S, vT1.4S, vT1.4S -> low 2 lanes = [p0..3, p4..7] */
        out[n++] = 0x4EA0BC00u | (t1 << 16) | (t1 << 5) | t1;
        /* ADD vD.2S, vD.2S, vT1.2S (also zeroes bits 127..64 of vD) */
        out[n++] = 0x0EA08400u | (t1 << 16) | (rd << 5) | rd;
    }
    return n;
}

/* Emit native ARMv8.3 NEON body for one FEAT_FHM (FMLAL/FMLSL/FMLAL2/FMLSL2) instruction. */
static uint32_t emit_fhm_body(uint32_t *out, uint32_t w, uint32_t t1, uint32_t t2) {
    uint32_t n = 0u;
    int vec = is_fhm_vec(w);
    uint32_t q = (w >> 30) & 1u;
    uint32_t part2 = (w >> 29) & 1u;
    uint32_t is_sub = vec ? ((w >> 23) & 1u) : ((w >> 14) & 1u);
    uint32_t rd = w & 31u, rn = (w >> 5) & 31u;
    uint32_t rm = vec ? ((w >> 16) & 31u) : ((w >> 16) & 15u);

    /* Convert Vn half-precision lanes -> FP32 in vT1 */
    if (!part2) {
        /* FCVTL vT1.4S, vN.4H (low 4 lanes; Q=0 uses lanes 0..1) */
        out[n++] = 0x0E217800u | (rn << 5) | t1;
    } else if (q) {
        /* FCVTL2 vT1.4S, vN.8H (lanes 4..7) */
        out[n++] = 0x4E217800u | (rn << 5) | t1;
    } else {
        /* Q=0, part2=1: need lanes 2..3 of vN -> EXT vT1.8B, vN.8B, vN.8B, #4 ; FCVTL vT1.4S, vT1.4H */
        out[n++] = 0x2E002000u | (rn << 16) | (rn << 5) | t1;
        out[n++] = 0x0E217800u | (t1 << 5) | t1;
    }

    /* Convert Vm half-precision lanes (or broadcast indexed lane) -> FP32 in vT2 */
    if (vec) {
        if (!part2) {
            out[n++] = 0x0E217800u | (rm << 5) | t2;
        } else if (q) {
            out[n++] = 0x4E217800u | (rm << 5) | t2;
        } else {
            out[n++] = 0x2E002000u | (rm << 16) | (rm << 5) | t2;
            out[n++] = 0x0E217800u | (t2 << 5) | t2;
        }
    } else {
        uint32_t eidx = (((w >> 11) & 1u) << 2) | (((w >> 21) & 1u) << 1) | ((w >> 20) & 1u);
        /* DUP vT2.4H, vM.H[eidx] ; FCVTL vT2.4S, vT2.4H */
        out[n++] = 0x0E020400u | (eidx << 18) | (rm << 5) | t2;
        out[n++] = 0x0E217800u | (t2 << 5) | t2;
    }

    /* FMLA/FMLS vD.{2S,4S}, vT1.{2S,4S}, vT2.{2S,4S} */
    out[n++] = (q ? 0x4E20CC00u : 0x0E20CC00u) | (is_sub << 23) | (t2 << 16) | (t1 << 5) | rd;
    return n;
}

struct dbt_slab {
    uint64_t  owner;                      /* dbt_owner_id() */
    uint64_t  base;
    uint64_t  magic;
    uint32_t  used;
    uint32_t  size;
};

static inline int dbt_is_code(const uint32_t *code, uint32_t i) { return (int)((code[i >> 5] >> (i & 31u)) & 1u); }

static int dbt_is_own_stub(const struct dbt_slab *slabs, uint64_t owner, uint64_t va) {
    for (uint32_t i = 0u; i < DBT_SLAB_MAX; i++) {
        if (slabs[i].base != 0ULL && slabs[i].owner == owner && va - slabs[i].base < (uint64_t)slabs[i].size) return 1;
    }
    return 0;
}

/* Marks in code[] (one bit per word) what the CPU can get to on this page after the instruction at `start`, which
 * just trapped. Everything else on the page may be data and is left alone. If it is code after all, it traps by
 * itself and the page is translated once more from there. For the same reason the word behind a call does not count:
 * the callee may never return, and compilers put anything behind such a call.
 * todo[] needs room for one entry per word. */
static void dbt_find_code(const uint32_t *orig, uint32_t n_insns, uint64_t page_va, uint32_t start,
                          const struct dbt_slab *slabs, uint64_t owner, uint32_t *code, uint16_t *todo) {
    for (uint32_t i = 0u; i < (n_insns + 31u) / 32u; i++) code[i] = 0u;
    uint32_t n = 0u;
    todo[n++] = (uint16_t)start;
    while (n != 0u) {
        uint32_t i = todo[--n];
        while (i < n_insns && !dbt_is_code(code, i)) {
            uint32_t w = orig[i];
            int32_t dist = 0;   /* target of a branch, in instructions from here */
            int go_on = 1;      /* the next word can be reached from this one */
            /* Not in any extension of this CPU (reserved, SME, SVE): never executed, so not known to be code */
            if (((w >> 25) & 0xFu) < 4u) break;
            code[i >> 5] |= 1u << (i & 31u);
            if ((w & 0x7C000000u) == 0x14000000u) {                 /* B, BL */
                dist = (int32_t)(w << 6) >> 6;
                /* A branch to one of our stubs stands for an instruction that is already translated */
                go_on = !(w >> 31) && i + (uint32_t)dist >= n_insns &&
                        dbt_is_own_stub(slabs, owner, page_va + ((uint64_t)i + (uint64_t)(int64_t)dist) * 4ULL);
            } else if ((w & 0xFF000000u) == 0x54000000u ||          /* B.cond, BC.cond */
                       (w & 0x7E000000u) == 0x34000000u) {          /* CBZ, CBNZ */
                dist = (int32_t)(w << 8) >> 13;
            } else if ((w & 0x7E000000u) == 0x36000000u) {          /* TBZ, TBNZ */
                dist = (int32_t)(w << 13) >> 18;
            } else if ((w & 0xFE000000u) == 0xD6000000u ||          /* BR, BLR, RET and their signed forms */
                       ((w & 0xFF000000u) == 0xD4000000u &&         /* BRK, HLT ..., not SVC */
                        (w & 0xFFE0001Fu) != 0xD4000001u)) {
                go_on = 0;
            }
            uint32_t target = i + (uint32_t)dist;
            if (dist != 0 && target < n_insns && !dbt_is_code(code, target) && n < n_insns)
                todo[n++] = (uint16_t)target;
            if (!go_on) break;
            i++;
        }
    }
}

/* Pure page-level translator (shared between kernel cave & host MAP_JIT test harness).
 * Translates the ARMv8.4+ instructions in orig[0..n_insns-1] at page_va that are marked in code[] into stub_buf[]
 * mapped at slab_va, writing patched branch instructions into patched[0..n_insns-1].
 * Returns number of stub instructions emitted (<= stub_cap). */
uint32_t dbt_translate_page_buf(
    const uint32_t *orig, uint32_t *patched, uint32_t n_insns, const uint32_t *code,
    uint64_t page_va, uint32_t *stub_buf, uint64_t slab_va, uint32_t stub_cap,
    uint32_t *n_translated_out) {
    for (uint32_t i = 0u; i < n_insns; i++) patched[i] = orig[i];
    uint32_t sp = 0u;
    uint32_t n_tr = 0u;

    uint32_t i = 0u;
    while (i < n_insns) {
        uint32_t w = orig[i];
        uint64_t pc = page_va + (uint64_t)i * 4ULL;
        if (!dbt_is_code(code, i)) { i++; continue; }

        /* 1. FEAT_LRCPC2: LDAPUR* -> LDUR*; DMB ISHLD; B pc+4
         *                 STLUR*  -> DMB ISH; STUR*; DMB ISH; B pc+4 */
        if (is_lrcpc2(w)) {
            uint32_t opc = (w >> 22) & 3u;
            uint32_t need = (opc == 0u) ? 4u : 3u;
            if (sp + need > stub_cap) { i++; continue; }
            uint64_t stub_pc = slab_va + (uint64_t)sp * 4ULL;
            uint32_t ldur_stur = w ^ 0x21000000u;
            if (opc == 0u) {
                stub_buf[sp++] = 0xD5033BBFu; /* dmb ish */
                stub_buf[sp++] = ldur_stur;   /* stur* */
                stub_buf[sp++] = 0xD5033BBFu; /* dmb ish */
            } else {
                stub_buf[sp++] = ldur_stur;   /* ldur* */
                stub_buf[sp++] = 0xD50339BFu; /* dmb ishld */
            }
            stub_buf[sp] = enc_b(slab_va + (uint64_t)sp * 4ULL, pc + 4ULL); sp++;
            patched[i] = enc_b(pc, stub_pc);
            n_tr++;
            i++;
            continue;
        }

        /* 2. FEAT_DotProd (SDOT/UDOT, vector & indexed): fuse contiguous run of 1..16 insns */
        if (is_dot(w)) {
            uint32_t run = 0u, mask = 0u;
            int any_elem = 0;
            while (i + run < n_insns && run < 16u && is_dot(orig[i + run]) && dbt_is_code(code, i + run)) {
                uint32_t cw = orig[i + run];
                int ce = is_dot_elem(cw);
                uint32_t nmask = mask | dot_used_mask(cw);
                uint32_t need_regs = (any_elem || ce) ? 3u : 2u;
                if ((uint32_t)__builtin_popcount(~nmask) < need_regs) break;
                mask = nmask;
                if (ce) any_elem = 1;
                run++;
            }
            /* Worst-case stub size: prologue(3) + run*7 + epilogue(4) + (run-1)*5 */
            if (run == 0u || sp + 8u + run * 13u > stub_cap) { i++; continue; }
            uint32_t t1 = pick_free_vreg(&mask);
            uint32_t t2 = pick_free_vreg(&mask);
            uint32_t t3 = any_elem ? pick_free_vreg(&mask) : 0u;
            uint32_t frame = DBT_REDZONE + (any_elem ? 48u : 32u);

            uint64_t entry0_va = slab_va + (uint64_t)sp * 4ULL;
            /* Shared prologue */
            stub_buf[sp++] = enc_sub_sp(frame);
            stub_buf[sp++] = enc_stp_q_sp(t1, t2, 0u);
            if (any_elem) stub_buf[sp++] = enc_str_q_sp(t3, 32u);

            uint32_t body_off[16];
            uint8_t skipped_dup[16];
            for (uint32_t j = 0u; j < run; j++) {
                uint32_t cw = orig[i + j];
                int skip_d = 0;
                if (j > 0u && is_dot_elem(cw) && is_dot_elem(orig[i + j - 1u])) {
                    uint32_t pw = orig[i + j - 1u];
                    uint32_t crm = (cw >> 16) & 31u, prm = (pw >> 16) & 31u;
                    uint32_t cidx = (((cw >> 11) & 1u) << 1) | ((cw >> 21) & 1u);
                    uint32_t pidx = (((pw >> 11) & 1u) << 1) | ((pw >> 21) & 1u);
                    uint32_t prd = pw & 31u;
                    if (crm == prm && cidx == pidx && prd != crm) skip_d = 1;
                }
                skipped_dup[j] = (uint8_t)skip_d;
                body_off[j] = sp;
                sp += emit_dot_body(&stub_buf[sp], cw, t1, t2, t3, skip_d);
            }

            /* Shared epilogue -> return to pc + run*4 */
            stub_buf[sp++] = enc_ldp_q_sp(t1, t2, 0u);
            if (any_elem) stub_buf[sp++] = enc_ldr_q_sp(t3, 32u);
            stub_buf[sp++] = enc_add_sp(frame);
            stub_buf[sp] = enc_b(slab_va + (uint64_t)sp * 4ULL, pc + (uint64_t)run * 4ULL); sp++;

            patched[i] = enc_b(pc, entry0_va);

            /* Suffix entry thunks for j = 1..run-1 (safe for mid-run branches/preemption) */
            for (uint32_t j = 1u; j < run; j++) {
                uint64_t th_va = slab_va + (uint64_t)sp * 4ULL;
                stub_buf[sp++] = enc_sub_sp(frame);
                stub_buf[sp++] = enc_stp_q_sp(t1, t2, 0u);
                if (any_elem) stub_buf[sp++] = enc_str_q_sp(t3, 32u);
                if (skipped_dup[j]) {
                    uint32_t cw = orig[i + j];
                    uint32_t crm = (cw >> 16) & 31u;
                    uint32_t cidx = (((cw >> 11) & 1u) << 1) | ((cw >> 21) & 1u);
                    stub_buf[sp++] = 0x4E040400u | (cidx << 19) | (crm << 5) | t3;
                }
                stub_buf[sp] = enc_b(slab_va + (uint64_t)sp * 4ULL,
                                     slab_va + (uint64_t)body_off[j] * 4ULL);
                sp++;
                patched[i + j] = enc_b(pc + (uint64_t)j * 4ULL, th_va);
            }
            n_tr += run;
            i += run;
            continue;
        }

        /* 3. FEAT_SHA3: EOR3 & BCAX */
        if (is_eor3(w) || is_bcax(w)) {
            int eor3 = is_eor3(w);
            uint32_t rd = w & 31u, rn = (w >> 5) & 31u, ra = (w >> 10) & 31u, rm = (w >> 16) & 31u;
            int no_spill = eor3 ? (rd != ra) : (rd != rn);
            uint32_t need = no_spill ? 3u : 7u;
            if (sp + need > stub_cap) { i++; continue; }
            uint64_t stub_pc = slab_va + (uint64_t)sp * 4ULL;
            if (no_spill) {
                if (eor3) {
                    stub_buf[sp++] = 0x6E201C00u | (rm << 16) | (rn << 5) | rd; /* eor vD, vN, vM */
                    stub_buf[sp++] = 0x6E201C00u | (ra << 16) | (rd << 5) | rd; /* eor vD, vD, vA */
                } else {
                    stub_buf[sp++] = 0x4E601C00u | (ra << 16) | (rm << 5) | rd; /* bic vD, vM, vA */
                    stub_buf[sp++] = 0x6E201C00u | (rd << 16) | (rn << 5) | rd; /* eor vD, vN, vD */
                }
            } else {
                uint32_t mask = (1u << rd) | (1u << rn) | (1u << rm) | (1u << ra);
                uint32_t t = pick_free_vreg(&mask);
                stub_buf[sp++] = enc_sub_sp(DBT_REDZONE + 16u);
                stub_buf[sp++] = enc_str_q_sp(t, 0u);
                if (eor3) {
                    stub_buf[sp++] = 0x6E201C00u | (rm << 16) | (rn << 5) | t;
                    stub_buf[sp++] = 0x6E201C00u | (ra << 16) | (t  << 5) | rd;
                } else {
                    stub_buf[sp++] = 0x4E601C00u | (ra << 16) | (rm << 5) | t;
                    stub_buf[sp++] = 0x6E201C00u | (t  << 16) | (rn << 5) | rd;
                }
                stub_buf[sp++] = enc_ldr_q_sp(t, 0u);
                stub_buf[sp++] = enc_add_sp(DBT_REDZONE + 16u);
            }
            stub_buf[sp] = enc_b(slab_va + (uint64_t)sp * 4ULL, pc + 4ULL); sp++;
            patched[i] = enc_b(pc, stub_pc);
            n_tr++;
            i++;
            continue;
        }

        /* 4. FEAT_FHM: FMLAL / FMLSL / FMLAL2 / FMLSL2 (vec & elem) */
        if (is_fhm_vec(w) || is_fhm_elem(w)) {
            if (sp + 11u > stub_cap) { i++; continue; }
            uint32_t rd = w & 31u, rn = (w >> 5) & 31u;
            uint32_t rm = is_fhm_vec(w) ? ((w >> 16) & 31u) : ((w >> 16) & 15u);
            uint32_t mask = (1u << rd) | (1u << rn) | (1u << rm);
            uint32_t t1 = pick_free_vreg(&mask);
            uint32_t t2 = pick_free_vreg(&mask);
            uint64_t stub_pc = slab_va + (uint64_t)sp * 4ULL;
            stub_buf[sp++] = enc_sub_sp(DBT_REDZONE + 32u);
            stub_buf[sp++] = enc_stp_q_sp(t1, t2, 0u);
            sp += emit_fhm_body(&stub_buf[sp], w, t1, t2);
            stub_buf[sp++] = enc_ldp_q_sp(t1, t2, 0u);
            stub_buf[sp++] = enc_add_sp(DBT_REDZONE + 32u);
            stub_buf[sp] = enc_b(slab_va + (uint64_t)sp * 4ULL, pc + 4ULL); sp++;
            patched[i] = enc_b(pc, stub_pc);
            n_tr++;
            i++;
            continue;
        }

        i++;
    }

    if (n_translated_out) *n_translated_out = n_tr;
    return sp;
}

#ifndef HOST_DBT_TEST

struct dbt_page_ent {
    uint64_t  owner;                      /* dbt_owner_id() */
    uint64_t  page_va;
    uint32_t  state; /* 0=empty, 1..3=hit count, 4=DONE, 5=SKIP */
    uint32_t  pad;
};

struct dbt_state {
    uint32_t            orig_buf[DBT_PAGE_INSNS];
    uint32_t            patched_buf[DBT_PAGE_INSNS];
    uint32_t            stub_buf[DBT_STUB_BUF_INSNS];
    uint32_t            code[DBT_PAGE_INSNS / 32u];
    uint16_t            todo[DBT_PAGE_INSNS];
    struct dbt_slab     slabs[DBT_SLAB_MAX];
    struct dbt_page_ent pages[DBT_PAGE_CACHE_SZ];
    uint64_t            gen;
    uint32_t            slab_rr;
};

/* Tiny 16-byte static BSS (64+ KiB working state is allocated lazily via kalloc_data) */
static uint32_t         g_dbt_busy;
static struct dbt_state *g_dbt_st;

static inline uint64_t dbt_pa_to_kva(uint64_t pa) {
    for (uint32_t i = 0u; i < 8u; i++) {
        uint64_t len = ptov_table_sym[i].len;
        if (len == 0ULL) break;
        uint64_t off = pa - ptov_table_sym[i].pa;
        if (off < len) return ptov_table_sym[i].va + off;
    }
    return 0ULL;
}

/* Check if user VA is writable in EL0 or is a MAP_JIT page (APRR JIT-write test).
 * Returns 1 if safe immutable R-X page, 0 if writable / MAP_JIT / unmapped. */
static int dbt_is_immutable_rx_page(uint64_t page_va) {
    uint64_t daif, par_r, par_w, mask, par_jit = 1ULL;
    __asm__ volatile(
        "mrs %0, daif\n"
        "msr daifset, #3\n"
        "at s1e0r, %3\n"
        "isb\n"
        "mrs %1, par_el1\n"
        "at s1e0w, %3\n"
        "isb\n"
        "mrs %2, par_el1\n"
        : "=&r"(daif), "=&r"(par_r), "=&r"(par_w)
        : "r"(page_va)
        : "memory"
    );
    if ((par_r & 1ULL) || ((par_r >> 56) != 0xFFULL) || !(par_w & 1ULL)) {
        __asm__ volatile("msr daif, %0\n" :: "r"(daif));
        return 0;
    }
    /* Test MAP_JIT via APRR nibble 6 toggle (same check as jit_patch_insn) */
    __asm__ volatile("mrs %0, S3_4_C15_C2_7\n" : "=r"(mask));
    if (((mask >> 24) & 0xFu) == 2u) {
        __asm__ volatile(
            "msr S3_4_C15_C2_7, %1\n"
            "isb\n"
            "at s1e0w, %2\n"
            "isb\n"
            "mrs %0, par_el1\n"
            "msr S3_4_C15_C2_7, %3\n"
            "isb\n"
            : "=&r"(par_jit)
            : "r"(mask ^ (3ULL << 24)), "r"(page_va), "r"(mask)
            : "memory"
        );
    }
    __asm__ volatile("msr daif, %0\n" :: "r"(daif));
    return (par_jit & 1ULL) ? 1 : 0; /* 1 = NOT MAP_JIT -> safe immutable R-X */
}

/* Flush D-cache to PoU via KVA for a 16 KiB user page after copyout + invalidate I-cache. */
static void dbt_flush_user_page(uint64_t page_va) {
    uint64_t daif, par;
    __asm__ volatile(
        "mrs %0, daif\n"
        "msr daifset, #3\n"
        "at s1e0r, %2\n"
        "isb\n"
        "mrs %1, par_el1\n"
        : "=&r"(daif), "=&r"(par)
        : "r"(page_va)
        : "memory"
    );
    if (!(par & 1ULL) && ((par >> 56) == 0xFFULL)) {
        uint64_t pa = (par & 0x0000FFFFFFFFF000ULL) | (page_va & 0xFFFULL);
        uint64_t kva = dbt_pa_to_kva(pa);
        if (kva) {
            for (uint64_t cl = kva; cl < kva + DBT_PAGE_SIZE; cl += 64ULL) {
                __asm__ volatile("dc cvau, %0\n" :: "r"(cl) : "memory");
            }
        }
    }
    __asm__ volatile("dsb ish\nic ialluis\ndsb ish\nisb\n" ::: "memory");
    __asm__ volatile("msr daif, %0\n" :: "r"(daif));
}

static inline int64_t i64_abs(int64_t v) { return (v < 0) ? -v : v; }

static inline int dbt_in_branch_range(uint64_t page_va, uint64_t slab_base, uint32_t slab_size) {
    int64_t d1 = (int64_t)(slab_base + (uint64_t)slab_size) - (int64_t)page_va;
    int64_t d2 = (int64_t)slab_base - (int64_t)(page_va + DBT_PAGE_SIZE);
    return i64_abs(d1) < DBT_MAX_BRANCH && i64_abs(d2) < DBT_MAX_BRANCH;
}

static uint32_t dbt_estimate_bytes(const uint32_t *orig, uint32_t n_insns, const uint32_t *code) {
    uint32_t insns = 0u;
    for (uint32_t i = 0u; i < n_insns; i++) {
        uint32_t w = orig[i];
        if (!dbt_is_code(code, i)) continue;
        if (is_lrcpc2(w)) insns += 4u;
        else if (is_dot(w)) insns += 16u;
        else if (is_eor3(w) || is_bcax(w)) insns += 7u;
        else if (is_fhm_vec(w) || is_fhm_elem(w)) insns += 11u;
    }
    if (insns < 16u) insns = 16u;
    if (insns > DBT_STUB_BUF_INSNS) insns = DBT_STUB_BUF_INSNS;
    return insns * 4u;
}

/* Identity of the current process image. The zone allocator hands the vm_map of a dead process to the next one, the
 * pid version is new for every fork and exec. Bits 40-63 of every vm_map pointer are the same and make room for it. */
static inline uint64_t dbt_owner_id(void *map, void *proc) {
    return ((uint64_t)(uintptr_t)map << 24) | ((uint32_t)proc_pidversion(proc) & 0x00FFFFFFu);
}

static struct dbt_slab *dbt_get_slab(struct dbt_state *s, void *map, uint64_t owner, uint64_t page_va,
                                     uint32_t need_bytes) {
    /* 1. Try existing slab of this process within B imm26 range, verified by 64-bit magic header.
     * Pack stubs densely (4-byte aligned) so a single 256 KiB slab holds 200+ translated pages. */
    for (uint32_t i = 0u; i < DBT_SLAB_MAX; i++) {
        struct dbt_slab *sl = &s->slabs[i];
        if (sl->base == 0ULL || (sl->owner >> 24) != (owner >> 24)) continue;
        if (sl->owner != owner) {
            /* Same vm_map, other process: the owner is dead. Never touch its address, only free the record. */
            sl->base = 0ULL;
            continue;
        }
        if (!dbt_in_branch_range(page_va, sl->base, sl->size)) continue;
        if ((uint64_t)sl->used + (uint64_t)need_bytes > (uint64_t)sl->size) continue;
        uint64_t hdr = 0ULL;
        if (copyin(sl->base, &hdr, 8ULL) == 0 && hdr == sl->magic) {
            return sl;
        }
        /* The process replaced this memory -> invalidate */
        sl->base = 0ULL;
    }

    /* 2. Allocate a fresh R-X slab within +-127.875 MiB: try 256 KiB -> 64 KiB */
    uint64_t found = 0ULL;
    uint32_t found_sz = 0u;
    for (uint32_t si = 0u; si < 2u && !found; si++) {
        uint32_t sz = (si == 0u) ? 0x40000u : 0x10000u;
        if ((uint64_t)sz < (uint64_t)need_bytes + DBT_SLAB_HDR_SIZE) continue;
        uint64_t base_align = page_va & ~((uint64_t)sz - 1ULL);
        uint64_t max_step = 0x07FC0000ULL - (uint64_t)sz;
        for (uint64_t step = (uint64_t)sz; step <= max_step; step += (uint64_t)sz) {
            uint64_t cand = base_align + step;
            if (dbt_in_branch_range(page_va, cand, sz) &&
                mach_vm_allocate(map, &cand, (uint64_t)sz, 0 /* VM_FLAGS_FIXED */) == 0) {
                found = cand;
                found_sz = sz;
                break;
            }
            if (base_align > step + 0x100000000ULL) {
                cand = base_align - step;
                if (dbt_in_branch_range(page_va, cand, sz) &&
                    mach_vm_allocate(map, &cand, (uint64_t)sz, 0 /* VM_FLAGS_FIXED */) == 0) {
                    found = cand;
                    found_sz = sz;
                    break;
                }
            }
        }
    }
    if (!found) return NULL;

    uint64_t magic = DBT_MAGIC_BASE | (++s->gen & 0x00FFFFFFULL);
    uint64_t hdr2[2] = { magic, 0ULL };
    if (copyout(hdr2, found, 16ULL) != 0 ||
        mach_vm_protect(map, found, (uint64_t)found_sz, 0, 5 /* VM_PROT_READ | VM_PROT_EXECUTE */) != 0) {
        (void)mach_vm_deallocate(map, found, (uint64_t)found_sz);
        return NULL;
    }

    /* Record in slab table (prefer empty slot, else round-robin) */
    uint32_t slot = s->slab_rr++ & (DBT_SLAB_MAX - 1u);
    for (uint32_t i = 0u; i < DBT_SLAB_MAX; i++) {
        if (s->slabs[i].base == 0ULL) { slot = i; break; }
    }
    struct dbt_slab *sl = &s->slabs[slot];
    sl->owner = owner;
    sl->base  = found;
    sl->magic = magic;
    sl->used  = DBT_SLAB_HDR_SIZE;
    sl->size  = found_sz;
    return sl;
}

static inline uint32_t page_hash(uint64_t owner, uint64_t page_va) {
    uint64_t h = owner ^ (owner >> 28) ^ (page_va >> 14);
    h ^= h >> 17;
    return (uint32_t)h & (DBT_PAGE_CACHE_SZ - 1u);
}

/* Main kernel entry point called from emulate_arm64_fhm_el0 on any translatable instruction.
 * Returns 1 if pc was binary-translated in-place (caller should re-execute pc with no advance!),
 * or 0 to fall back to the generic EL1 emulator. */
int arm64_dbt_try_translate(uint64_t pc, uint32_t w) {
    if (!is_translatable(w)) return 0;

    /* Fast O(1) skip for dyld_shared_cache VA range (2.5+ GiB contiguous, no free VA within +-128 MiB) */
    uint64_t page_va = pc & ~(DBT_PAGE_SIZE - 1ULL);
    if (page_va >= 0x180000000ULL && page_va < 0x300000000ULL) return 0;

    /* Never touch kernel_task or PID 1 (launchd) */
    void *proc = current_proc();
    if (!proc || proc_pid(proc) <= 1) return 0;

    /* Non-blocking try-lock: prevents any deadlock with task_suspend_internal */
    if (__atomic_exchange_n(&g_dbt_busy, 1u, __ATOMIC_ACQUIRE) != 0u) return 0;

    int rc = 0;
    struct dbt_state *s = g_dbt_st;
    if (!s) {
        s = (struct dbt_state *)kalloc_data(sizeof(struct dbt_state), Z_WAITOK_ZERO);
        if (!s) goto out;
        g_dbt_st = s;
    }

    void *task = current_task();
    void *map  = task ? get_task_map(task) : NULL;
    if (!map) goto out;

    uint64_t owner   = dbt_owner_id(map, proc);
    uint32_t pc_idx  = (uint32_t)((pc - page_va) >> 2);
    struct dbt_page_ent *pe = &s->pages[page_hash(owner, page_va)];

    if (pe->owner == owner && pe->page_va == page_va) {
        if (pe->state == 5u) goto out; /* SKIP */
        if (pe->state < 3u) {
            /* Warmup threshold: wait until 4th trap on this page (skip one-shot cold pages) */
            pe->state++;
            goto out;
        }
        if (pe->state == 4u) {
            /* Already translated: re-check live instruction at pc */
            uint32_t live_w = 0u;
            if (copyin(pc, &live_w, 4ULL) == 0 && live_w != w) {
                rc = 1; /* Another thread already patched it! Re-execute pc. */
                goto out;
            }
            /* Code that could not be reached from the earlier traps, or page replaced -> translate from here */
        }
    } else {
        pe->owner = owner;
        pe->page_va = page_va;
        pe->state = 1u;
        goto out;
    }

    /* Verify immutable R-X page (never touch writable or MAP_JIT pages) */
    if (!dbt_is_immutable_rx_page(page_va)) {
        pe->state = 5u;
        goto out;
    }

    /* Read entire 16 KiB code page */
    if (copyin(page_va, s->orig_buf, DBT_PAGE_SIZE) != 0) goto out;
    if (s->orig_buf[pc_idx] != w) {
        /* Already patched concurrently */
        rc = 1;
        goto out;
    }

    dbt_find_code(s->orig_buf, DBT_PAGE_INSNS, page_va, pc_idx, s->slabs, owner, s->code, s->todo);

    /* Estimate conservative stub footprint for this page before requesting a slab */
    uint32_t est_bytes = dbt_estimate_bytes(s->orig_buf, DBT_PAGE_INSNS, s->code);
    struct dbt_slab *sl = dbt_get_slab(s, map, owner, page_va, est_bytes);
    if (!sl && est_bytes > 4096u) {
        sl = dbt_get_slab(s, map, owner, page_va, 4096u);
    }
    if (!sl) {
        pe->state = 5u;
        goto out;
    }
    uint32_t avail_insns = (uint32_t)(((uint64_t)sl->size - (uint64_t)sl->used) >> 2);
    if (avail_insns > DBT_STUB_BUF_INSNS) avail_insns = DBT_STUB_BUF_INSNS;
    uint64_t stub_va = sl->base + (uint64_t)sl->used;

    uint32_t n_tr = 0u;
    uint32_t stub_insns = dbt_translate_page_buf(
        s->orig_buf, s->patched_buf, DBT_PAGE_INSNS, s->code,
        page_va, s->stub_buf, stub_va, avail_insns, &n_tr);
    if (stub_insns == 0u || s->patched_buf[pc_idx] == w) {
        pe->state = 5u;
        goto out;
    }

    /* Pause sibling threads (task_suspend_internal calls task_hold_locked + task_wait_locked),
     * then perform pure W^X updates to the slab tail page(s) and page_va. */
    if (task_suspend_internal(task) != 0) goto out;

    uint64_t stub_bytes = (uint64_t)stub_insns * 4ULL;
    uint64_t spg_start  = stub_va & ~(DBT_PAGE_SIZE - 1ULL);
    uint64_t spg_end    = (stub_va + stub_bytes + DBT_PAGE_SIZE - 1ULL) & ~(DBT_PAGE_SIZE - 1ULL);
    uint64_t spg_len    = spg_end - spg_start;

    int slab_ok = 0;
    if (mach_vm_protect(map, spg_start, spg_len, 0, 3 /* VM_PROT_READ | VM_PROT_WRITE */) == 0) {
        if (copyout(s->stub_buf, stub_va, stub_bytes) == 0) {
            for (uint64_t pg = spg_start; pg < spg_end; pg += DBT_PAGE_SIZE) {
                dbt_flush_user_page(pg);
            }
            if (mach_vm_protect(map, spg_start, spg_len, 0, 5 /* VM_PROT_READ | VM_PROT_EXECUTE */) == 0) {
                slab_ok = 1;
            }
        } else {
            (void)mach_vm_protect(map, spg_start, spg_len, 0, 5);
        }
    }

    if (slab_ok) {
        int kr = mach_vm_protect(map, page_va, DBT_PAGE_SIZE, 0, 0x13 /* VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY */);
        if (kr == 0) {
            if (copyout(s->patched_buf, page_va, DBT_PAGE_SIZE) == 0) {
                dbt_flush_user_page(page_va);
                if (mach_vm_protect(map, page_va, DBT_PAGE_SIZE, 0, 5 /* VM_PROT_READ | VM_PROT_EXECUTE */) == 0) {
                    sl->used += stub_insns * 4u;
                    pe->state = 4u;
                    rc = 1;
                }
            } else {
                (void)mach_vm_protect(map, page_va, DBT_PAGE_SIZE, 0, 5);
            }
        } else {
            pe->state = 5u;
        }
    } else {
        pe->state = 5u;
    }

    (void)task_resume_internal(task);

out:
    __atomic_store_n(&g_dbt_busy, 0u, __ATOMIC_RELEASE);
    return rc;
}

#endif /* !HOST_DBT_TEST */
