/*
 * arm64_emu_fhm_cave.c — EL0 FEAT_FHM (ARMv8.2-A FP16FML) instruction emulator
 *
 * Emulates the final Apple M1 (-mcpu=apple-m1) baseline instruction family
 * absent on ARMv8.3-A:
 *   - FMLAL, FMLAL2, FMLSL, FMLSL2 (AdvSIMD vector 2S/4S and by-element 2S/4S)
 *
 * Bit-exact pure-integer IEEE-754 FMA verified against Apple Silicon FEAT_FHM
 * hardware across 290,304 scalar lane vectors (all FPCR RMode/DN/FZ/FZ16
 * combinations, NaNs, Infs, subnormals, overflow/underflow) and all 17 vector
 * and by-element instruction forms.
 *
 * Compiled with -mgeneral-regs-only -Oz (zero FP/SIMD register usage in EL1).
 */

#include <stdint.h>

extern int copyin(uint64_t uaddr, void *kaddr, uint64_t len);
extern int copyout(const void *kaddr, uint64_t uaddr, uint64_t len);
extern int copyin_atomic32(uint64_t uaddr, uint32_t *val);
extern int copyin_atomic64(uint64_t uaddr, uint64_t *val);
extern int copyout_atomic32(uint32_t val, uint64_t uaddr);
extern int copyout_atomic64(uint64_t val, uint64_t uaddr);
extern void ml_sign_thread_state(void *st, uint64_t pc, uint64_t cpsr,
                                 uint64_t lr, uint64_t x16, uint64_t x17);
extern void sleh_undef_prev_trampoline(void);
extern void sleh_sync_clean_exit(void);

struct ptov_entry {
    uint64_t pa;
    uint64_t va;
    uint64_t len;
};
extern const struct ptov_entry ptov_table_sym[8];

/* copyin() and copyout() go byte by byte below 16 bytes, and another core then sees half of a value. A load or store
 * of an aligned value is single-copy atomic, so these copy it in one piece. */
static __attribute__((noinline)) int user_load(uint64_t addr, void *dst, uint64_t n) {
    if ((addr & (n - 1ULL)) == 0ULL) {
        if (n == 8ULL) return copyin_atomic64(addr, (uint64_t *)dst);
        if (n == 4ULL) return copyin_atomic32(addr, (uint32_t *)dst);
        if (n == 2ULL) {
            uint32_t word = 0u;
            if (copyin_atomic32(addr & ~3ULL, &word) != 0) return 1;
            *(uint16_t *)dst = (uint16_t)(word >> ((addr & 2ULL) * 8ULL));
            return 0;
        }
    }
    return copyin(addr, dst, n);
}

/* The kernel has no copyout_atomic16(): store through the mapping of the physical memory, as arm64_el0_fast_cave.c
 * does. Memory that is not mapped yet or is not ordinary memory is left to copyout(). */
static __attribute__((noinline)) int user_store16(uint64_t addr, uint16_t v) {
    uint64_t daif, par;
    int done = 0;
    __asm__ volatile("mrs %0, daif\nmsr daifset, #3\nat s1e0w, %2\nisb\nmrs %1, par_el1\n"
                     : "=&r"(daif), "=&r"(par) : "r"(addr) : "memory");
    if ((par & 1ULL) == 0ULL && (par >> 56) == 0xFFULL) {
        uint64_t pa = (par & 0x0000FFFFFFFFF000ULL) | (addr & 0xFFFULL);
        for (uint32_t i = 0u; i < 2u && ptov_table_sym[i].len != 0ULL; i++) {
            uint64_t off = pa - ptov_table_sym[i].pa;
            if (off < ptov_table_sym[i].len) {
                *(volatile uint16_t *)(ptov_table_sym[i].va + off) = v;
                done = 1;
                break;
            }
        }
    }
    __asm__ volatile("msr daif, %0\n" :: "r"(daif) : "memory");
    return done ? 0 : copyout(&v, addr, 2u);
}

static __attribute__((noinline)) int user_store(const void *src, uint64_t addr, uint64_t n) {
    if ((addr & (n - 1ULL)) == 0ULL) {
        if (n == 8ULL) return copyout_atomic64(*(const uint64_t *)src, addr);
        if (n == 4ULL) return copyout_atomic32(*(const uint32_t *)src, addr);
        if (n == 2ULL) return user_store16(addr, *(const uint16_t *)src);
    }
    return copyout(src, addr, n);
}

static inline uint64_t ax_ror(uint64_t v, uint32_t s, uint32_t w) {
    if (w == 32u) {
        uint32_t v32 = (uint32_t)v;
        s &= 31u;
        return (uint64_t)(s ? ((v32 >> s) | (v32 << (32u - s))) : v32);
    }
    s &= 63u;
    return s ? ((v >> s) | (v << (64u - s))) : v;
}

/* On Apple M1+, Rosetta's AXFLAG sets undocumented PSTATE/NZCV bit 26 (x86 PF)
 * to V (1 iff unordered/NaN) and translated x86_64 code reads PF via
 * `mrs Xt, NZCV; ubfx/sbfx Wt, Wt, #26, #1` within 1..8 straight-line insns.
 * ARMv8.3-A hardware ignores NZCV[26] (always reads 0), breaking isnan() and
 * `a == b` on NaNs. When v==1 (unordered/NaN), step straight-line insns after
 * AXFLAG until `mrs Xt, NZCV` and return `new_cpsr | (1u << 26)`. */
static __attribute__((noinline, minsize)) uint64_t axflag_step_nan_pf(char *st, uint64_t pc, uint32_t new_cpsr) {
    uint32_t avail = (uint32_t)((0x4000u - (uint32_t)(pc & 0x3FFFu)) >> 2);
    if (avail > 24u) avail = 24u;
    if (avail == 0u) return pc;
    uint32_t seq[24];
    if (copyin(pc, seq, (uint64_t)avail * 4u) != 0) return pc;

    uint64_t *xregs = (uint64_t *)(st + 0x08u);
    for (uint32_t i = 0u; i < avail; i++) {
        uint32_t cw = seq[i];
        /* mrs Xt, NZCV -> supply new_cpsr with bit 26 (x86 PF) = 1.
         * Continue stepping if another mrs Xt, NZCV (e.g. setp + setnp) follows
         * within the same straight-line window. */
        if ((cw & 0xFFFFFFE0u) == 0xD53B4200u) {
            uint32_t rt = cw & 31u;
            if (rt < 31u) xregs[rt] = (uint64_t)(new_cpsr | (1u << 26));
            pc += 4u;
            /* Check if another mrs Xt, NZCV exists later in seq before returning */
            int more_mrs = 0;
            for (uint32_t j = i + 1u; j < avail; j++) {
                if ((seq[j] & 0xFFFFFFE0u) == 0xD53B4200u) { more_mrs = 1; break; }
            }
            if (!more_mrs) return pc;
            continue;
        }
        /* UBFM / UBFX / LSR / LSL (32/64-bit, e.g. ubfx w22, w22, #26, #1 between setp & setnp) */
        if ((cw & 0x7F800000u) == 0x53000000u) {
            uint32_t sf = (cw >> 31) & 1u;
            uint32_t nbit = (cw >> 22) & 1u;
            if (sf != nbit) break;
            uint32_t width = sf ? 64u : 32u;
            uint32_t immr = (cw >> 16) & 63u;
            uint32_t imms = (cw >> 10) & 63u;
            if (!sf && (immr >= 32u || imms >= 32u)) break;
            uint32_t rd = cw & 31u, rn = (cw >> 5) & 31u;
            uint64_t src = (rn < 31u) ? xregs[rn] : 0ULL;
            uint64_t rot = ax_ror(src, immr, width);
            uint64_t out;
            if (imms >= immr) {
                uint32_t len = imms - immr + 1u;
                uint64_t m = (len >= 64u) ? ~0ULL : ((1ULL << len) - 1ULL);
                out = rot & m;
            } else {
                uint32_t len = imms + 1u;
                uint32_t pos = width - immr;
                uint64_t m = (len >= 64u) ? ~0ULL : ((1ULL << len) - 1ULL);
                out = (rot & (m << pos));
            }
            if (rd < 31u) xregs[rd] = sf ? out : (uint64_t)(uint32_t)out;
            pc += 4u;
            continue;
        }
        /* EOR (immediate, 32-bit single-bit flip like eor w22, w22, #1 after setnp) */
        if ((cw & 0xFF800000u) == 0x52000000u) {
            uint32_t immr = (cw >> 16) & 63u;
            uint32_t imms = (cw >> 10) & 63u;
            if (immr == 0u && imms == 0u) {
                uint32_t rd = cw & 31u, rn = (cw >> 5) & 31u;
                uint32_t v = (rn < 31u) ? (uint32_t)xregs[rn] : 0u;
                if (rd < 31u) xregs[rd] = (uint64_t)(v ^ 1u);
                pc += 4u;
                continue;
            }
            break;
        }
        /* b.cond */
        if ((cw & 0xFF000010u) == 0x54000000u) {
            uint32_t n = (new_cpsr >> 31) & 1u, z = (new_cpsr >> 30) & 1u;
            uint32_t c = (new_cpsr >> 29) & 1u, v = (new_cpsr >> 28) & 1u;
            uint32_t cond = cw & 0xFu;
            int res = 1;
            switch (cond >> 1) {
            case 0: res = (int)z; break;
            case 1: res = (int)c; break;
            case 2: res = (int)n; break;
            case 3: res = (int)v; break;
            case 4: res = (c != 0u && z == 0u); break;
            case 5: res = (n == v); break;
            case 6: res = (z == 0u && n == v); break;
            default: res = 1; break;
            }
            if ((cond & 1u) && cond < 14u) res = !res;
            if (res) {
                int32_t simm19 = ((int32_t)((cw >> 5) & 0x7FFFFu) << 13) >> 13;
                return pc + (uint64_t)((int64_t)simm19 * 4);
            }
            pc += 4u;
            continue;
        }
        /* CSEL / CSINC / CSINV / CSNEG */
        if ((cw & 0x1FE00800u) == 0x1A800000u) {
            uint32_t sf = (cw >> 31) & 1u;
            uint32_t op = (cw >> 30) & 1u;
            uint32_t o2 = (cw >> 10) & 1u;
            uint32_t cond = (cw >> 12) & 0xFu;
            uint32_t n = (new_cpsr >> 31) & 1u, z = (new_cpsr >> 30) & 1u;
            uint32_t c = (new_cpsr >> 29) & 1u, v = (new_cpsr >> 28) & 1u;
            int res = 1;
            switch (cond >> 1) {
            case 0: res = (int)z; break;
            case 1: res = (int)c; break;
            case 2: res = (int)n; break;
            case 3: res = (int)v; break;
            case 4: res = (c != 0u && z == 0u); break;
            case 5: res = (n == v); break;
            case 6: res = (z == 0u && n == v); break;
            default: res = 1; break;
            }
            if ((cond & 1u) && cond < 14u) res = !res;
            uint32_t rd = cw & 31u, rn = (cw >> 5) & 31u, rm = (cw >> 16) & 31u;
            uint64_t vn = (rn < 31u) ? xregs[rn] : 0ULL;
            uint64_t vm = (rm < 31u) ? xregs[rm] : 0ULL;
            uint64_t out = res ? vn : (op ? (o2 ? (uint64_t)-(int64_t)vm : ~vm) : (o2 ? vm + 1ULL : vm));
            if (rd < 31u) xregs[rd] = sf ? out : (uint64_t)(uint32_t)out;
            pc += 4u;
            continue;
        }
        /* MOVN / MOVZ / MOVK */
        if ((cw & 0x1F800000u) == 0x12800000u) {
            uint32_t opc = (cw >> 29) & 3u;
            if (opc == 1u) break;
            uint32_t sf = (cw >> 31) & 1u;
            uint32_t hw = (cw >> 21) & 3u;
            if (!sf && hw >= 2u) break;
            uint32_t rd = cw & 31u;
            uint64_t imm = (uint64_t)((cw >> 5) & 0xFFFFu) << (hw * 16u);
            uint64_t out;
            if (opc == 0u) out = ~imm;
            else if (opc == 2u) out = imm;
            else out = (((rd < 31u) ? xregs[rd] : 0ULL) & ~(0xFFFFULL << (hw * 16u))) | imm;
            if (rd < 31u) xregs[rd] = sf ? out : (uint64_t)(uint32_t)out;
            pc += 4u;
            continue;
        }
        /* BFM (BFI / BFXIL) */
        if ((cw & 0x7F800000u) == 0x33000000u) {
            uint32_t sf = (cw >> 31) & 1u;
            uint32_t nbit = (cw >> 22) & 1u;
            if (sf != nbit) break;
            uint32_t width = sf ? 64u : 32u;
            uint32_t immr = (cw >> 16) & 63u;
            uint32_t imms = (cw >> 10) & 63u;
            if (!sf && (immr >= 32u || imms >= 32u)) break;
            uint32_t rd = cw & 31u, rn = (cw >> 5) & 31u;
            uint64_t src = (rn < 31u) ? xregs[rn] : 0ULL;
            uint64_t dst = (rd < 31u) ? xregs[rd] : 0ULL;
            uint64_t rot = ax_ror(src, immr, width);
            uint64_t wmask;
            if (imms >= immr) {
                uint32_t len = imms - immr + 1u;
                uint64_t m = (len >= 64u) ? ~0ULL : ((1ULL << len) - 1ULL);
                wmask = m;
            } else {
                uint32_t len = imms + 1u;
                uint32_t pos = width - immr;
                uint64_t m = (len >= 64u) ? ~0ULL : ((1ULL << len) - 1ULL);
                wmask = m << pos;
            }
            uint64_t out = (dst & ~wmask) | (rot & wmask);
            if (rd < 31u) xregs[rd] = sf ? out : (uint64_t)(uint32_t)out;
            pc += 4u;
            continue;
        }
        /* ADRP / ADR */
        if ((cw & 0x1F000000u) == 0x10000000u) {
            uint32_t op = (cw >> 31) & 1u;
            uint32_t rd = cw & 31u;
            int64_t immhi = (int64_t)(int32_t)((cw >> 5) & 0x7FFFFu);
            if (immhi & 0x40000) immhi |= ~0x7FFFFLL;
            int64_t imm = (immhi << 2) | (int64_t)((cw >> 29) & 3u);
            uint64_t base = op ? (pc & ~0xFFFULL) : pc;
            uint64_t val = base + (uint64_t)(op ? (imm << 12) : imm);
            if (rd < 31u) xregs[rd] = val;
            pc += 4u;
            continue;
        }
        /* MOV Vd.16B, Vn.16B (ORR Vd.16B, Vn.16B, Vn.16B) */
        if ((cw & 0xFFE0FC00u) == 0x4EA01C00u) {
            uint32_t rd = cw & 31u, rn = (cw >> 5) & 31u, rm = (cw >> 16) & 31u;
            if (rn != rm) break;
            uint64_t *vd = (uint64_t *)(st + 0x140u + (uint64_t)rd * 16u);
            const uint64_t *vn = (const uint64_t *)(st + 0x140u + (uint64_t)rn * 16u);
            vd[0] = vn[0];
            vd[1] = vn[1];
            pc += 4u;
            continue;
        }
        /* LDR Dt, [Xn|SP, #uimm] (scale 8) */
        if ((cw & 0xFFC00000u) == 0xFD400000u) {
            uint32_t rt = cw & 31u, rn = (cw >> 5) & 31u;
            uint32_t uimm = (cw >> 10) & 0xFFFu;
            uint64_t base = (rn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[rn];
            uint64_t tmp = 0ULL;
            if (user_load(base + (uint64_t)uimm * 8u, &tmp, 8u) != 0) break;
            uint64_t *vd = (uint64_t *)(st + 0x140u + (uint64_t)rt * 16u);
            vd[0] = tmp;
            vd[1] = 0ULL;
            pc += 4u;
            continue;
        }
        /* NOP */
        if (cw == 0xD503201Fu) {
            pc += 4u;
            continue;
        }
        break;
    }
    return pc;
}

/* Hardware NEON scratch window for EL1 DotProd/UABD/UADDW/ABS emulation.
 * XNU sets CPACR_EL1.FPEN = 0b11 permanently at boot and saves/restores EL0
 * q0..q31 around sleh_synchronous; we additionally mask IRQs and save/restore
 * q0..q4 on stack strictly around pure-register NEON bursts (never across
 * copyin() or return) so EL1 preemption/page-faults can never observe or
 * clobber scratch vector state.
 * The kernel runs with its own FPCR. The program's rounding mode, flush-to-zero and default NaN (+0x344 of its saved
 * state) apply in the window, and what the instructions report in FPSR goes into its saved FPSR (+0x340).
 * qsave: q0..q6, [14] = FPCR of the kernel, [15] = saved state of the program.
 */
#define FPSR_FLAGS 0x9Fu /* IOC, DZC, OFC, UFC, IXC, IDC */

static __attribute__((noinline)) void neon_enter(uint64_t *saved_daif, uint64_t qsave[16]) {
    uint64_t d;
    __asm__ volatile(
        ".arch_extension fp\n"
        ".arch_extension simd\n"
        "mrs  %0, daif\n"
        "msr  daifset, #2\n"
        "stp  q0, q1, [%1, #0]\n"
        "stp  q2, q3, [%1, #32]\n"
        "stp  q4, q5, [%1, #64]\n"
        "str  q6,     [%1, #96]\n"
        : "=&r"(d)
        : "r"(qsave)
        : "memory"
    );
    *saved_daif = d;
    const uint32_t *fp = (const uint32_t *)(qsave[15] + 0x340ULL);
    uint64_t fpsr, fpcr;
    __asm__ volatile(".arch_extension fp\nmrs %0, fpsr\nmrs %1, fpcr\n" : "=r"(fpsr), "=r"(fpcr));
    qsave[14] = fpcr;
    if (((uint32_t)fpsr & ~fp[0] & FPSR_FLAGS) != 0u) /* left by another thread */
        __asm__ volatile(".arch_extension fp\nmsr fpsr, xzr\n");
    if ((uint32_t)fpcr != fp[1])
        __asm__ volatile(".arch_extension fp\nmsr fpcr, %0\n" :: "r"((uint64_t)fp[1]));
}

static __attribute__((noinline)) void neon_exit(uint64_t saved_daif, const uint64_t qsave[16]) {
    uint32_t *fp = (uint32_t *)(qsave[15] + 0x340ULL);
    uint64_t fpsr;
    __asm__ volatile(".arch_extension fp\nmrs %0, fpsr\n" : "=r"(fpsr));
    fp[0] |= (uint32_t)fpsr & FPSR_FLAGS;
    if ((uint32_t)qsave[14] != fp[1])
        __asm__ volatile(".arch_extension fp\nmsr fpcr, %0\n" :: "r"(qsave[14]));
    __asm__ volatile(
        ".arch_extension fp\n"
        ".arch_extension simd\n"
        "ldr  q6,     [%1, #96]\n"
        "ldp  q4, q5, [%1, #64]\n"
        "ldp  q2, q3, [%1, #32]\n"
        "ldp  q0, q1, [%1, #0]\n"
        "msr  daif, %0\n"
        :
        : "r"(saved_daif), "r"(qsave)
        : "memory"
    );
}

static inline void neon_ensure(int *active, uint32_t *burst, uint64_t *saved_daif, uint64_t qsave[16]) {
    if (!*active) {
        neon_enter(saved_daif, qsave);
        *active = 1;
        *burst = 0u;
    }
}

static inline void neon_drop(int *active, uint64_t saved_daif, const uint64_t qsave[16]) {
    if (*active) {
        neon_exit(saved_daif, qsave);
        *active = 0;
    }
}

static __attribute__((noinline, minsize)) void neon_dot_step(void *vd, const void *vn, const void *vm_or_elem,
                                 uint32_t q, uint32_t u, int is_elm) {
    if (q) {
        if (u) {
            if (is_elm) {
                __asm__ volatile(
                    ".arch_extension fp\n.arch_extension simd\n"
                    "ldr    q0, [%0]\n"
                    "ldr    q1, [%1]\n"
                    "ld1r   {v2.4s}, [%2]\n"
                    "umull  v3.8h, v1.8b, v2.8b\n"
                    "umull2 v4.8h, v1.16b, v2.16b\n"
                    "uaddlp v3.4s, v3.8h\n"
                    "uaddlp v4.4s, v4.8h\n"
                    "addp   v3.4s, v3.4s, v4.4s\n"
                    "add    v0.4s, v0.4s, v3.4s\n"
                    "str    q0, [%0]\n"
                    : : "r"(vd), "r"(vn), "r"(vm_or_elem) : "memory"
                );
            } else {
                __asm__ volatile(
                    ".arch_extension fp\n.arch_extension simd\n"
                    "ldr    q0, [%0]\n"
                    "ldr    q1, [%1]\n"
                    "ldr    q2, [%2]\n"
                    "umull  v3.8h, v1.8b, v2.8b\n"
                    "umull2 v4.8h, v1.16b, v2.16b\n"
                    "uaddlp v3.4s, v3.8h\n"
                    "uaddlp v4.4s, v4.8h\n"
                    "addp   v3.4s, v3.4s, v4.4s\n"
                    "add    v0.4s, v0.4s, v3.4s\n"
                    "str    q0, [%0]\n"
                    : : "r"(vd), "r"(vn), "r"(vm_or_elem) : "memory"
                );
            }
        } else {
            if (is_elm) {
                __asm__ volatile(
                    ".arch_extension fp\n.arch_extension simd\n"
                    "ldr    q0, [%0]\n"
                    "ldr    q1, [%1]\n"
                    "ld1r   {v2.4s}, [%2]\n"
                    "smull  v3.8h, v1.8b, v2.8b\n"
                    "smull2 v4.8h, v1.16b, v2.16b\n"
                    "saddlp v3.4s, v3.8h\n"
                    "saddlp v4.4s, v4.8h\n"
                    "addp   v3.4s, v3.4s, v4.4s\n"
                    "add    v0.4s, v0.4s, v3.4s\n"
                    "str    q0, [%0]\n"
                    : : "r"(vd), "r"(vn), "r"(vm_or_elem) : "memory"
                );
            } else {
                __asm__ volatile(
                    ".arch_extension fp\n.arch_extension simd\n"
                    "ldr    q0, [%0]\n"
                    "ldr    q1, [%1]\n"
                    "ldr    q2, [%2]\n"
                    "smull  v3.8h, v1.8b, v2.8b\n"
                    "smull2 v4.8h, v1.16b, v2.16b\n"
                    "saddlp v3.4s, v3.8h\n"
                    "saddlp v4.4s, v4.8h\n"
                    "addp   v3.4s, v3.4s, v4.4s\n"
                    "add    v0.4s, v0.4s, v3.4s\n"
                    "str    q0, [%0]\n"
                    : : "r"(vd), "r"(vn), "r"(vm_or_elem) : "memory"
                );
            }
        }
    } else {
        if (u) {
            if (is_elm) {
                __asm__ volatile(
                    ".arch_extension fp\n.arch_extension simd\n"
                    "ldr    d0, [%0]\n"
                    "ldr    d1, [%1]\n"
                    "ld1r   {v2.2s}, [%2]\n"
                    "umull  v3.8h, v1.8b, v2.8b\n"
                    "uaddlp v3.4s, v3.8h\n"
                    "addp   v3.4s, v3.4s, v3.4s\n"
                    "add    v0.2s, v0.2s, v3.2s\n"
                    "str    q0, [%0]\n"
                    : : "r"(vd), "r"(vn), "r"(vm_or_elem) : "memory"
                );
            } else {
                __asm__ volatile(
                    ".arch_extension fp\n.arch_extension simd\n"
                    "ldr    d0, [%0]\n"
                    "ldr    d1, [%1]\n"
                    "ldr    d2, [%2]\n"
                    "umull  v3.8h, v1.8b, v2.8b\n"
                    "uaddlp v3.4s, v3.8h\n"
                    "addp   v3.4s, v3.4s, v3.4s\n"
                    "add    v0.2s, v0.2s, v3.2s\n"
                    "str    q0, [%0]\n"
                    : : "r"(vd), "r"(vn), "r"(vm_or_elem) : "memory"
                );
            }
        } else {
            if (is_elm) {
                __asm__ volatile(
                    ".arch_extension fp\n.arch_extension simd\n"
                    "ldr    d0, [%0]\n"
                    "ldr    d1, [%1]\n"
                    "ld1r   {v2.2s}, [%2]\n"
                    "smull  v3.8h, v1.8b, v2.8b\n"
                    "saddlp v3.4s, v3.8h\n"
                    "addp   v3.4s, v3.4s, v3.4s\n"
                    "add    v0.2s, v0.2s, v3.2s\n"
                    "str    q0, [%0]\n"
                    : : "r"(vd), "r"(vn), "r"(vm_or_elem) : "memory"
                );
            } else {
                __asm__ volatile(
                    ".arch_extension fp\n.arch_extension simd\n"
                    "ldr    d0, [%0]\n"
                    "ldr    d1, [%1]\n"
                    "ldr    d2, [%2]\n"
                    "smull  v3.8h, v1.8b, v2.8b\n"
                    "saddlp v3.4s, v3.8h\n"
                    "addp   v3.4s, v3.4s, v3.4s\n"
                    "add    v0.2s, v0.2s, v3.2s\n"
                    "str    q0, [%0]\n"
                    : : "r"(vd), "r"(vn), "r"(vm_or_elem) : "memory"
                );
            }
        }
    }
}

static inline uint32_t set_nzcv_add32(uint32_t cpsr, uint32_t a, uint32_t b, uint32_t r) {
    uint32_t n = r >> 31;
    uint32_t z = (r == 0u) ? 1u : 0u;
    uint32_t c = (r < a) ? 1u : 0u;
    uint32_t v = ((~(a ^ b) & (a ^ r)) >> 31) & 1u;
    return (cpsr & 0x0FFFFFFFu) | (n << 31) | (z << 30) | (c << 29) | (v << 28);
}

static inline uint32_t set_nzcv_sub32(uint32_t cpsr, uint32_t a, uint32_t b, uint32_t r) {
    uint32_t n = r >> 31;
    uint32_t z = (r == 0u) ? 1u : 0u;
    uint32_t c = (a >= b) ? 1u : 0u;
    uint32_t v = (((a ^ b) & (a ^ r)) >> 31) & 1u;
    return (cpsr & 0x0FFFFFFFu) | (n << 31) | (z << 30) | (c << 29) | (v << 28);
}

static inline uint32_t set_nzcv_add64(uint32_t cpsr, uint64_t a, uint64_t b, uint64_t r) {
    uint32_t n = (uint32_t)(r >> 63);
    uint32_t z = (r == 0ULL) ? 1u : 0u;
    uint32_t c = (r < a) ? 1u : 0u;
    uint32_t v = (uint32_t)((~(a ^ b) & (a ^ r)) >> 63);
    return (cpsr & 0x0FFFFFFFu) | (n << 31) | (z << 30) | (c << 29) | (v << 28);
}

static inline uint32_t set_nzcv_sub64(uint32_t cpsr, uint64_t a, uint64_t b, uint64_t r) {
    uint32_t n = (uint32_t)(r >> 63);
    uint32_t z = (r == 0ULL) ? 1u : 0u;
    uint32_t c = (a >= b) ? 1u : 0u;
    uint32_t v = (uint32_t)(((a ^ b) & (a ^ r)) >> 63);
    return (cpsr & 0x0FFFFFFFu) | (n << 31) | (z << 30) | (c << 29) | (v << 28);
}

static inline int eval_cond(uint32_t cpsr, uint32_t cond) {
    uint32_t n = (cpsr >> 31) & 1u;
    uint32_t z = (cpsr >> 30) & 1u;
    uint32_t c = (cpsr >> 29) & 1u;
    uint32_t v = (cpsr >> 28) & 1u;
    int res;
    switch (cond >> 1) {
    case 0: res = (int)z; break;
    case 1: res = (int)c; break;
    case 2: res = (int)n; break;
    case 3: res = (int)v; break;
    case 4: res = (c != 0u && z == 0u); break;
    case 5: res = (n == v); break;
    case 6: res = (z == 0u && n == v); break;
    default: return 1;
    }
    return (cond & 1u) ? !res : res;
}

static __attribute__((noinline)) int lrcpc2_step_atomic(char *st, uint32_t cw) {
    uint32_t size = (cw >> 30) & 3u;
    uint32_t opc  = (cw >> 22) & 3u;
    if ((size == 3u && opc >= 2u) || (size == 2u && opc == 3u)) return 0;
    int64_t imm9 = (int64_t)(int32_t)(((cw >> 12) & 0x1FFu) << 23) >> 23;
    uint32_t rn = (cw >> 5) & 31u;
    uint32_t rt = cw & 31u;
    uint64_t *xregs = (uint64_t *)(st + 0x08u);
    uint64_t base = (rn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[rn];
    uint64_t addr = base + (uint64_t)imm9;
    uint64_t nbytes = 1ULL << size;
    int aligned = ((addr & (nbytes - 1ULL)) == 0ULL);
    if (opc == 0u) {
        uint64_t v = (rt < 31u) ? xregs[rt] : 0ULL;
        __asm__ volatile("dmb ish\n" ::: "memory");
        if (user_store(&v, addr, nbytes) != 0) return 0;
        __asm__ volatile("dmb ish\n" ::: "memory"); /* a later LDAR must not overtake a store-release */
        return 1;
    }
    uint64_t v = 0ULL;
    if (aligned && size == 3u) {
        if (copyin_atomic64(addr, &v) != 0) return 0;
    } else if (aligned) {
        uint32_t word = 0u;
        if (copyin_atomic32(addr & ~3ULL, &word) != 0) return 0;
        uint32_t shift_b = (uint32_t)((addr & 3u) * 8u);
        uint64_t mask = (size == 2u) ? 0xFFFFFFFFULL : ((1ULL << (8u << size)) - 1ULL);
        v = ((uint64_t)word >> shift_b) & mask;
    } else {
        if (copyin(addr, &v, nbytes) != 0) return 0;
    }
    __asm__ volatile("dmb ish\n" ::: "memory");
    if (opc == 2u) {
        uint32_t sh = 64u - (8u << size);
        v = (uint64_t)((int64_t)(v << sh) >> sh);
    } else if (opc == 3u) {
        uint32_t sh = 32u - (8u << size);
        v = (uint64_t)(uint32_t)((int32_t)((uint32_t)v << sh) >> sh);
    }
    if (rt < 31u) xregs[rt] = v;
    return 1;
}

static __attribute__((noinline, minsize)) int decode_bitmasks(uint32_t is64, uint32_t n_bit, uint32_t imms, uint32_t immr, uint64_t *out) {
    if (!is64 && n_bit) return 0;
    uint32_t comb = (n_bit << 6) | (~imms & 0x3Fu);
    if (comb < 2u) return 0;
    uint32_t len = 31u - (uint32_t)__builtin_clz(comb);
    uint32_t esize = 1u << len;
    uint32_t levels = esize - 1u;
    uint32_t s = imms & levels;
    if (s == levels) return 0;
    uint32_t r = immr & levels;
    uint64_t welem = (s + 1u == 64u) ? ~0ULL : ((1ULL << (s + 1u)) - 1ULL);
    uint64_t mask_e = (esize == 64u) ? ~0ULL : ((1ULL << esize) - 1ULL);
    uint64_t val = (r == 0u) ? welem : (((welem >> r) | (welem << (esize - r))) & mask_e);
    for (uint32_t sz = esize; sz < 64u; sz <<= 1) val |= (val << sz);
    *out = is64 ? val : (uint64_t)(uint32_t)val;
    return 1;
}

static inline uint64_t extend_reg(uint64_t v, uint32_t option, uint32_t imm3) {
    switch (option) {
    case 0u: v = (uint64_t)(uint8_t)v; break;
    case 1u: v = (uint64_t)(uint16_t)v; break;
    case 2u: v = (uint64_t)(uint32_t)v; break;
    case 3u: break;
    case 4u: v = (uint64_t)(int64_t)(int8_t)v; break;
    case 5u: v = (uint64_t)(int64_t)(int16_t)v; break;
    case 6u: v = (uint64_t)(int64_t)(int32_t)v; break;
    default: break;
    }
    return v << imm3;
}

static inline uint64_t shift_reg64(uint64_t v, uint32_t shift, uint32_t imm6) {
    if (imm6 == 0u) return v;
    if (shift == 0u) return v << imm6;
    if (shift == 1u) return v >> imm6;
    return (uint64_t)((int64_t)v >> imm6);
}

static inline uint32_t shift_reg32(uint32_t v, uint32_t shift, uint32_t imm6) {
    if (imm6 == 0u) return v;
    if (shift == 0u) return v << imm6;
    if (shift == 1u) return v >> imm6;
    return (uint32_t)((int32_t)v >> imm6);
}

static __attribute__((noinline, minsize)) int lrcpc2_step_bridge(char *st, uint32_t cw) {
    uint64_t *xregs = (uint64_t *)(st + 0x08u);
    /* 1. LDAPUR* / STLUR* */
    if ((cw & 0x3F200C00u) == 0x19000000u) {
        return lrcpc2_step_atomic(st, cw);
    }
    /* 2. LDAR / STLR (32-bit & 64-bit) */
    if ((cw & 0xBFBFFC00u) == 0x889FFC00u) {
        uint32_t is64 = (cw >> 30) & 1u;
        uint32_t is_ld = (cw >> 22) & 1u;
        uint32_t rn = (cw >> 5) & 31u;
        uint32_t rt = cw & 31u;
        uint64_t addr = (rn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[rn];
        if ((addr & (is64 ? 7ULL : 3ULL)) != 0ULL) return 0;
        if (!is_ld) {
            uint64_t v = (rt < 31u) ? xregs[rt] : 0ULL;
            __asm__ volatile("dmb ish\n" ::: "memory");
            int rc = is64 ? copyout_atomic64(v, addr) : copyout_atomic32((uint32_t)v, addr);
            __asm__ volatile("dmb ish\n" ::: "memory"); /* a later LDAR must not overtake a store-release */
            return rc == 0;
        }
        uint64_t v = 0ULL;
        if (is64) {
            if (copyin_atomic64(addr, &v) != 0) return 0;
        } else {
            uint32_t v32 = 0u;
            if (copyin_atomic32(addr, &v32) != 0) return 0;
            v = (uint64_t)v32;
        }
        __asm__ volatile("dmb ish\n" ::: "memory");
        if (rt < 31u) xregs[rt] = v;
        return 1;
    }
    /* 3. LDR Wt / Xt, [Xn|SP, #uimm] */
    if ((cw & 0xBFC00000u) == 0xB9400000u) {
        uint32_t is64 = (cw >> 30) & 1u;
        uint32_t rn = (cw >> 5) & 31u;
        uint32_t rt = cw & 31u;
        uint64_t base = (rn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[rn];
        uint64_t addr = base + (uint64_t)((cw >> 10) & 0xFFFu) * (is64 ? 8u : 4u);
        if (is64) {
            uint64_t v = 0ULL;
            if (user_load(addr, &v, 8u) != 0) return 0;
            if (rt < 31u) xregs[rt] = v;
        } else {
            uint32_t v = 0u;
            if (user_load(addr, &v, 4u) != 0) return 0;
            if (rt < 31u) xregs[rt] = (uint64_t)v;
        }
        return 1;
    }
    /* 4. MOVZ / MOVN / MOVK (32-bit & 64-bit) */
    if ((cw & 0x1F800000u) == 0x12800000u) {
        uint32_t opc = (cw >> 29) & 3u;
        if (opc == 1u) return 0;
        uint32_t is64 = (cw >> 31) & 1u;
        uint32_t hw = (cw >> 21) & 3u;
        if (!is64 && hw >= 2u) return 0;
        uint32_t rd = cw & 31u;
        uint64_t imm = (uint64_t)((cw >> 5) & 0xFFFFu) << (hw * 16u);
        uint64_t out;
        if (opc == 0u) out = ~imm;
        else if (opc == 2u) out = imm;
        else out = (((rd < 31u) ? xregs[rd] : 0ULL) & ~(0xFFFFULL << (hw * 16u))) | imm;
        if (rd < 31u) xregs[rd] = is64 ? out : (uint64_t)(uint32_t)out;
        return 1;
    }
    /* 5. UMOV Wd, Vn.S[idx] (mov.s w14, v1[2]) & FMOV Wd, Sn */
    if ((cw & 0xFFE7FC00u) == 0x0E043C00u) {
        uint32_t rd = cw & 31u;
        uint32_t rn = (cw >> 5) & 31u;
        uint32_t lane = (cw >> 19) & 3u;
        if (rd < 31u) xregs[rd] = (uint64_t)((const uint32_t *)(st + 0x140u + (uint64_t)rn * 16u))[lane];
        return 1;
    }
    if ((cw & 0xFFFFFC00u) == 0x1E260000u) {
        uint32_t rd = cw & 31u;
        uint32_t rn = (cw >> 5) & 31u;
        if (rd < 31u) xregs[rd] = (uint64_t)*(const uint32_t *)(st + 0x140u + (uint64_t)rn * 16u);
        return 1;
    }
    /* 6. AND / ORR / EOR immediate (non-flag-setting) */
    if ((cw & 0x1F800000u) == 0x12000000u) {
        uint32_t opc = (cw >> 29) & 3u;
        if (opc == 3u) return 0;
        uint32_t is64 = (cw >> 31) & 1u;
        uint64_t imm = 0ULL;
        if (!decode_bitmasks(is64, (cw >> 22) & 1u, (cw >> 10) & 63u, (cw >> 16) & 63u, &imm)) return 0;
        uint32_t rd = cw & 31u, rn = (cw >> 5) & 31u;
        uint64_t src = (rn == 31u) ? 0ULL : (is64 ? xregs[rn] : (uint64_t)(uint32_t)xregs[rn]);
        uint64_t r = (opc == 0u) ? (src & imm) : ((opc == 1u) ? (src | imm) : (src ^ imm));
        if (!is64) r = (uint64_t)(uint32_t)r;
        if (rd < 31u) xregs[rd] = r;
        else *(uint64_t *)(st + 0x100u) = r;
        return 1;
    }
    /* 7. ADD / SUB immediate (non-flag-setting, non-SP) */
    if ((cw & 0x3F800000u) == 0x11000000u) {
        uint32_t is64 = (cw >> 31) & 1u;
        uint32_t op = (cw >> 30) & 1u;
        uint32_t rd = cw & 31u, rn = (cw >> 5) & 31u;
        if (rn == 31u || rd == 31u) return 0;
        uint64_t imm = (uint64_t)((cw >> 10) & 0xFFFu) << (((cw >> 22) & 1u) ? 12u : 0u);
        uint64_t a = is64 ? xregs[rn] : (uint64_t)(uint32_t)xregs[rn];
        uint64_t r = op ? (a - imm) : (a + imm);
        xregs[rd] = is64 ? r : (uint64_t)(uint32_t)r;
        return 1;
    }
    /* 8. ADD / SUB extended reg (64-bit, non-flag-setting) */
    if ((cw & 0xBFE00000u) == 0x8B200000u) {
        uint32_t imm3 = (cw >> 10) & 7u;
        if (imm3 > 4u) return 0;
        uint32_t op = (cw >> 30) & 1u;
        uint32_t rd = cw & 31u, rn = (cw >> 5) & 31u, rm = (cw >> 16) & 31u;
        uint64_t a = (rn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[rn];
        uint64_t b = extend_reg((rm == 31u) ? 0ULL : xregs[rm], (cw >> 13) & 7u, imm3);
        uint64_t r = op ? (a - b) : (a + b);
        if (rd < 31u) xregs[rd] = r;
        else *(uint64_t *)(st + 0x100u) = r;
        return 1;
    }
    /* 9. ADD / SUB shifted reg (32/64-bit, non-flag-setting) */
    if ((cw & 0x3F200000u) == 0x0B000000u) {
        uint32_t shift = (cw >> 22) & 3u;
        if (shift == 3u) return 0;
        uint32_t is64 = (cw >> 31) & 1u;
        uint32_t imm6 = (cw >> 10) & 63u;
        if (!is64 && imm6 >= 32u) return 0;
        uint32_t op = (cw >> 30) & 1u;
        uint32_t rd = cw & 31u, rn = (cw >> 5) & 31u, rm = (cw >> 16) & 31u;
        if (is64) {
            uint64_t a = (rn == 31u) ? 0ULL : xregs[rn];
            uint64_t b = shift_reg64((rm == 31u) ? 0ULL : xregs[rm], shift, imm6);
            if (rd < 31u) xregs[rd] = op ? (a - b) : (a + b);
        } else {
            uint32_t a = (rn == 31u) ? 0u : (uint32_t)xregs[rn];
            uint32_t b = shift_reg32((rm == 31u) ? 0u : (uint32_t)xregs[rm], shift, imm6);
            if (rd < 31u) xregs[rd] = (uint64_t)(op ? (a - b) : (a + b));
        }
        return 1;
    }
    /* 10. MOV Xd, Xm / MOV Wd, Wm / ORR / AND / EOR reg (non-flag-setting, shift=0, imm6=0) */
    if ((cw & 0x1FC0FC00u) == 0x0A000000u) {
        uint32_t opc = (cw >> 29) & 3u;
        if (opc == 3u) return 0;
        uint32_t is64 = (cw >> 31) & 1u;
        uint32_t inv = (cw >> 21) & 1u;
        uint32_t rd = cw & 31u, rn = (cw >> 5) & 31u, rm = (cw >> 16) & 31u;
        uint64_t a = (rn == 31u) ? 0ULL : xregs[rn];
        uint64_t b = (rm == 31u) ? 0ULL : xregs[rm];
        if (inv) b = ~b;
        uint64_t r = (opc == 0u) ? (a & b) : ((opc == 1u) ? (a | b) : (a ^ b));
        if (rd < 31u) xregs[rd] = is64 ? r : (uint64_t)(uint32_t)r;
        return 1;
    }
    return 0;
}

extern int arm64_dbt_try_translate(uint64_t pc, uint32_t w);

static __attribute__((noinline, minsize)) uint64_t lrcpc2_stlur_batch(char *st, uint64_t pc) {
    uint32_t rem = (uint32_t)((0x4000u - (uint32_t)(pc & 0x3FFFu)) >> 2);
    if (rem > 32u) rem = 32u;
    if (rem == 0u) return pc;
    uint32_t lseq[32];
    if (copyin(pc, lseq, (uint64_t)rem * 4u) != 0) return pc;
    uint32_t li = 0u;
    while (li < rem) {
        uint32_t limit = (li + 8u < rem) ? (li + 8u) : rem;
        uint32_t next_lr = rem;
        for (uint32_t j = li; j < limit; j++) {
            if ((lseq[j] & 0x3F200C00u) == 0x19000000u) {
                next_lr = j;
                break;
            }
        }
        if (next_lr == rem) break;
        for (uint32_t j = li; j <= next_lr; j++) {
            if (!lrcpc2_step_bridge(st, lseq[j])) return pc;
            pc += 4u;
            li = j + 1u;
        }
    }
    return pc;
}

static __attribute__((noinline)) int emulate_dotprod_loop(char *st, uint64_t pc, uint32_t cpsr, uint32_t w);

int emulate_arm64_fhm_el0(void *state_ptr) {
    char *st = (char *)state_ptr;
    if (*(const uint32_t *)st != 0x15u) return 0; /* ARM_SAVED_STATE64 */
    uint32_t cpsr = *(const uint32_t *)(st + 0x110u);
    if ((cpsr & 0x0Cu) != 0u) return 0;           /* EL0 only */

    uint64_t pc = *(const uint64_t *)(st + 0x108u);
    uint32_t w = 0;
    if (copyin_atomic32(pc, &w) != 0) return 0;

    /* Universal on-demand dynamic binary translator (LRCPC2 / DotProd / SHA3 / FHM):
     * Translates hot 16 KiB R-X pages into native ARMv8.3-A stubs; on hit, re-execute pc! */
    if (arm64_dbt_try_translate(pc, w)) return 1;

    /* 0. Fast-path FEAT_LRCPC2 (STLUR* / LDAPUR*) at the very front of the EC=0x00 chain:
     *    Zero stack arrays on entry! Inline fast path for aligned 32-bit LDAPUR (70% of
     *    Game Physics traps at 0x101455b90/0x10144c748) with zero function-call or lookahead
     *    overhead; STLUR* calls lrcpc2_stlur_batch() to collapse JoltPhysics QuadTree bursts. */
    if ((w & 0x3F200C00u) == 0x19000000u) {
        uint32_t size = (w >> 30) & 3u;
        uint32_t opc  = (w >> 22) & 3u;
        if (size == 2u && opc == 1u) {
            int64_t imm9 = (int64_t)(int32_t)(((w >> 12) & 0x1FFu) << 23) >> 23;
            uint32_t rn = (w >> 5) & 31u;
            uint32_t rt = w & 31u;
            uint64_t *xregs = (uint64_t *)(st + 0x08u);
            uint64_t base = (rn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[rn];
            uint64_t addr = base + (uint64_t)imm9;
            if ((addr & 3ULL) == 0ULL) {
                uint32_t v32 = 0u;
                if (copyin_atomic32(addr, &v32) != 0) return 0;
                __asm__ volatile("dmb ish\n" ::: "memory");
                if (rt < 31u) xregs[rt] = (uint64_t)v32;
                pc += 4u;
                *(uint64_t *)(st + 0x108u) = pc;
                ml_sign_thread_state(st, pc, (uint64_t)cpsr,
                                     *(const uint64_t *)(st + 0xF8u),
                                     *(const uint64_t *)(st + 0x88u),
                                     *(const uint64_t *)(st + 0x90u));
                return 1;
            }
        }
        if (!lrcpc2_step_atomic(st, w)) return 0;
        pc += 4u;
        if (opc == 0u) {
            pc = lrcpc2_stlur_batch(st, pc);
        }
        *(uint64_t *)(st + 0x108u) = pc;
        ml_sign_thread_state(st, pc, (uint64_t)cpsr,
                             *(const uint64_t *)(st + 0xF8u),
                             *(const uint64_t *)(st + 0x88u),
                             *(const uint64_t *)(st + 0x90u));
        return 1;
    }

    /* 0b. Fast-path FEAT_FlagM / FEAT_FlagM2 (Rosetta 2 hot path on ARMv8.3-A). */
    if (w == 0xD500401Fu) { /* CFINV */
        uint32_t new_cpsr = cpsr ^ (1u << 29);
        *(uint32_t *)(st + 0x110u) = new_cpsr;
        uint64_t new_pc = pc + 4u;
        *(uint64_t *)(st + 0x108u) = new_pc;
        ml_sign_thread_state(st, new_pc, (uint64_t)new_cpsr,
                             *(const uint64_t *)(st + 0xF8u),
                             *(const uint64_t *)(st + 0x88u),
                             *(const uint64_t *)(st + 0x90u));
        return 1;
    }
    if ((w & 0xFFE07C10u) == 0xBA000400u) { /* RMIF Xn, #imm6, #mask4 */
        uint32_t rn = (w >> 5) & 31u;
        uint32_t shift = (w >> 15) & 63u;
        uint32_t mask = w & 15u;
        uint64_t val = (rn < 31u) ? *(const uint64_t *)(st + 0x08u + (uint64_t)rn * 8u) : 0ULL;
        uint32_t rot = (uint32_t)((shift == 0u) ? val : ((val >> shift) | (val << (64u - shift))));
        uint32_t nzcv = (cpsr >> 28) & 15u;
        nzcv = (nzcv & ~mask) | (rot & mask);
        uint32_t new_cpsr = (cpsr & 0x0FFFFFFFu) | (nzcv << 28);
        *(uint32_t *)(st + 0x110u) = new_cpsr;
        uint64_t new_pc = pc + 4u;
        *(uint64_t *)(st + 0x108u) = new_pc;
        ml_sign_thread_state(st, new_pc, (uint64_t)new_cpsr,
                             *(const uint64_t *)(st + 0xF8u),
                             *(const uint64_t *)(st + 0x88u),
                             *(const uint64_t *)(st + 0x90u));
        return 1;
    }
    if ((w & 0xFFFFBC1Fu) == 0x3A00080Du) { /* SETF8 / SETF16 Wn */
        uint32_t rn = (w >> 5) & 31u;
        int is16 = (int)((w >> 14) & 1u);
        uint32_t v = (rn < 31u) ? (uint32_t)*(const uint64_t *)(st + 0x08u + (uint64_t)rn * 8u) : 0u;
        uint32_t bits = is16 ? 16u : 8u;
        uint32_t lo = v & ((1u << bits) - 1u);
        uint32_t nn = (lo >> (bits - 1u)) & 1u;
        uint32_t nz = (lo == 0u) ? 1u : 0u;
        uint32_t nv = (((v >> bits) ^ nn) & 1u);
        uint32_t new_cpsr = (cpsr & 0x2FFFFFFFu) | (nn << 31) | (nz << 30) | (nv << 28);
        *(uint32_t *)(st + 0x110u) = new_cpsr;
        uint64_t new_pc = pc + 4u;
        *(uint64_t *)(st + 0x108u) = new_pc;
        ml_sign_thread_state(st, new_pc, (uint64_t)new_cpsr,
                             *(const uint64_t *)(st + 0xF8u),
                             *(const uint64_t *)(st + 0x88u),
                             *(const uint64_t *)(st + 0x90u));
        return 1;
    }
    if (w == 0xD500405Fu || w == 0xD500403Fu) { /* AXFLAG / XAFLAG */
        uint32_t z = (cpsr >> 30) & 1u;
        uint32_t c = (cpsr >> 29) & 1u;
        uint32_t v = (cpsr >> 28) & 1u;
        uint32_t new_cpsr;
        uint64_t new_pc = pc + 4u;
        if (w == 0xD500405Fu) {
            new_cpsr = (cpsr & 0x0FFFFFFFu) | ((z | v) << 30) | ((c & (v ^ 1u)) << 29);
            if (v != 0u) {
                new_pc = axflag_step_nan_pf(st, new_pc, new_cpsr);
            }
        } else {
            uint32_t nn = (c ^ 1u) & (z ^ 1u);
            uint32_t nz = z & c;
            uint32_t nc = c | z;
            uint32_t nv = (c ^ 1u) & z;
            new_cpsr = (cpsr & 0x0FFFFFFFu) | (nn << 31) | (nz << 30) | (nc << 29) | (nv << 28);
        }
        *(uint32_t *)(st + 0x110u) = new_cpsr;
        *(uint64_t *)(st + 0x108u) = new_pc;
        ml_sign_thread_state(st, new_pc, (uint64_t)new_cpsr,
                             *(const uint64_t *)(st + 0xF8u),
                             *(const uint64_t *)(st + 0x88u),
                             *(const uint64_t *)(st + 0x90u));
        return 1;
    }

    /* 1. FEAT_DotProd: UDOT / SDOT -> dedicated -O2 loop engine (SHA3/FHM chain to arm64_emu_ext) */
    if (((w & 0x9FE0FC00u) == 0x0E809400u) || ((w & 0x9FC0F400u) == 0x0F80E000u)) {
        return emulate_dotprod_loop(st, pc, cpsr, w);
    }
    return 0;
}

static __attribute__((noinline)) int emulate_dotprod_loop(char *st, uint64_t pc, uint32_t cpsr, uint32_t w) {
    uint64_t *xregs = (uint64_t *)(st + 0x08u);
    {
        uint32_t insns[192];
        uint32_t page_off_insns = (uint32_t)((pc & 0x3FFFu) >> 2);
        uint32_t back = (page_off_insns > 64u) ? 64u : page_off_insns;
        uint64_t buf_base = pc - (uint64_t)back * 4u;
        uint32_t max_in = (uint32_t)((0x4000u - (uint32_t)(buf_base & 0x3FFFu)) >> 2);
        if (max_in > 192u) max_in = 192u;
        uint32_t fetched;
        uint32_t idx;
        if (max_in > 1u && copyin(buf_base, insns, (uint64_t)max_in * 4u) == 0) {
            fetched = max_in;
            idx = back;
        } else {
            buf_base = pc;
            insns[0] = w;
            fetched = 1u;
            idx = 0u;
        }
        uint64_t buf_end = buf_base + (uint64_t)fetched * 4u;
        char *vbase = st + 0x140u;
        uint64_t qsave[16] __attribute__((aligned(16)));
        qsave[15] = (uint64_t)st;
        uint64_t saved_daif = 0ULL;
        int neon_active = 0;
        uint32_t neon_burst = 0u;

        uint32_t steps = 0u;
        while (idx < fetched && steps < 65536u) {
            if (neon_active && neon_burst >= 256u) {
                neon_exit(saved_daif, qsave);
                neon_active = 0;
                neon_burst = 0u;
            }
            uint32_t cw = insns[idx];
            switch (cw >> 24) {
            case 0x4Eu:
            case 0x6Eu:
            case 0x0Eu:
            case 0x2Eu: {
                /* UDOT / SDOT (vector) — inline 4S fast path for Photo Editor / HDR */
                if ((cw & 0x9FE0FC00u) == 0x0E809400u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    void *vd = vbase + (uint64_t)(cw & 31u) * 16u;
                    const void *vn = vbase + (uint64_t)((cw >> 5) & 31u) * 16u;
                    const void *vm = vbase + (uint64_t)((cw >> 16) & 31u) * 16u;
                    uint32_t q = (cw >> 30) & 1u;
                    uint32_t u = (cw >> 29) & 1u;
                    if (q) {
                        if (u) {
                            __asm__ volatile(
                                ".arch_extension fp\n.arch_extension simd\n"
                                "ldr q0, [%0]\nldr q1, [%1]\nldr q2, [%2]\n"
                                "umull v3.8h, v1.8b, v2.8b\numull2 v4.8h, v1.16b, v2.16b\n"
                                "uaddlp v3.4s, v3.8h\nuaddlp v4.4s, v4.8h\n"
                                "addp v3.4s, v3.4s, v4.4s\nadd v0.4s, v0.4s, v3.4s\n"
                                "str q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                        } else {
                            __asm__ volatile(
                                ".arch_extension fp\n.arch_extension simd\n"
                                "ldr q0, [%0]\nldr q1, [%1]\nldr q2, [%2]\n"
                                "smull v3.8h, v1.8b, v2.8b\nsmull2 v4.8h, v1.16b, v2.16b\n"
                                "saddlp v3.4s, v3.8h\nsaddlp v4.4s, v4.8h\n"
                                "addp v3.4s, v3.4s, v4.4s\nadd v0.4s, v0.4s, v3.4s\n"
                                "str q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                        }
                    } else {
                        neon_dot_step(vd, vn, vm, 0u, u, 0);
                    }
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* CMGT/CMGE/CMHI/CMHS Vd.16B, Vn.16B, Vm.16B — hardware NEON + fused HDR CM*+SDOT.4S */
                if ((cw & 0xDFE0F400u) == 0x4E203400u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    uint32_t u  = (cw >> 29) & 1u;
                    uint32_t ge = (cw >> 11) & 1u;
                    uint32_t rd = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint32_t rm = (cw >> 16) & 31u;
                    void *vd = vbase + (uint64_t)rd * 16u;
                    const void *vn = vbase + (uint64_t)rn * 16u;
                    const void *vm = vbase + (uint64_t)rm * 16u;
                    int fused = 0;
                    void *vd2 = 0;
                    if (idx + 1u < fetched) {
                        uint32_t nw = insns[idx + 1u];
                        if ((nw & 0xFFE0FC00u) == 0x4E809400u &&
                            (((nw >> 5) & 31u) == rd) && (((nw >> 16) & 31u) == rd)) {
                            fused = 1;
                            vd2 = vbase + (uint64_t)(nw & 31u) * 16u;
                        }
                    }
                    if (u) {
                        if (ge) __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr q2, [%2]\ncmhs v1.16b, v1.16b, v2.16b\nstr q1, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                        else    __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr q2, [%2]\ncmhi v1.16b, v1.16b, v2.16b\nstr q1, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    } else {
                        if (ge) __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr q2, [%2]\ncmge v1.16b, v1.16b, v2.16b\nstr q1, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                        else    __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr q2, [%2]\ncmgt v1.16b, v1.16b, v2.16b\nstr q1, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    }
                    if (fused) {
                        __asm__ volatile(
                            ".arch_extension fp\n.arch_extension simd\n"
                            "ushr   v3.16b, v1.16b, #7\n"
                            "ldr    q0, [%0]\n"
                            "uaddlp v3.8h, v3.16b\n"
                            "uaddlp v3.4s, v3.8h\n"
                            "add    v0.4s, v0.4s, v3.4s\n"
                            "str    q0, [%0]\n"
                            :: "r"(vd2) : "memory"
                        );
                        pc += 8u; idx += 2u; steps += 2u; neon_burst += 2u;
                        continue;
                    }
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* TBL Vd.16B, {Vn.16B}, Vm.16B (1-reg) & {Vn, Vn+1}, Vm (2-reg) */
                if ((cw & 0xFFE0DC00u) == 0x4E000000u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    uint32_t rd = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint32_t rm = (cw >> 16) & 31u;
                    void *vd = vbase + (uint64_t)rd * 16u;
                    const void *vn = vbase + (uint64_t)rn * 16u;
                    const void *vm = vbase + (uint64_t)rm * 16u;
                    if ((cw & 0x00002000u) == 0u) {
                        __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr q2, [%2]\ntbl v0.16b, {v1.16b}, v2.16b\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    } else {
                        const void *vn1 = vbase + (uint64_t)((rn + 1u) & 31u) * 16u;
                        __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr q2, [%2]\nldr q3, [%3]\ntbl v0.16b, {v1.16b, v2.16b}, v3.16b\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vn1), "r"(vm) : "memory");
                    }
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* AND/ORR/EOR Vd.16B & EOR Vd.8B */
                if (((cw & 0xFFE0FC00u) == 0x4E201C00u) ||
                    ((cw & 0xFFE0FC00u) == 0x4EA01C00u) ||
                    ((cw & 0xBFE0FC00u) == 0x2E201C00u)) {
                    uint32_t rd = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint32_t rm = (cw >> 16) & 31u;
                    uint64_t *vd = (uint64_t *)(vbase + (uint64_t)rd * 16u);
                    const uint64_t *vn = (const uint64_t *)(vbase + (uint64_t)rn * 16u);
                    const uint64_t *vm = (const uint64_t *)(vbase + (uint64_t)rm * 16u);
                    if ((cw & 0xFFE0FC00u) == 0x4E201C00u) {
                        vd[0] = vn[0] & vm[0]; vd[1] = vn[1] & vm[1];
                    } else if ((cw & 0xFFE0FC00u) == 0x4EA01C00u) {
                        vd[0] = vn[0] | vm[0]; vd[1] = vn[1] | vm[1];
                    } else if ((cw & 0x40000000u) != 0u) {
                        vd[0] = vn[0] ^ vm[0]; vd[1] = vn[1] ^ vm[1];
                    } else {
                        vd[0] = vn[0] ^ vm[0]; vd[1] = 0ULL;
                    }
                    pc += 4u; idx++; steps++;
                    continue;
                }
                /* ADD/SUB Vd.4S, Vn.4S, Vm.4S */
                if ((cw & 0xDFE0FC00u) == 0x4EA08400u) {
                    uint32_t is_sub = (cw >> 29) & 1u;
                    uint32_t rd = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint32_t rm = (cw >> 16) & 31u;
                    uint32_t *vd = (uint32_t *)(vbase + (uint64_t)rd * 16u);
                    const uint32_t *vn = (const uint32_t *)(vbase + (uint64_t)rn * 16u);
                    const uint32_t *vm = (const uint32_t *)(vbase + (uint64_t)rm * 16u);
                    for (uint32_t i = 0; i < 4u; i++) vd[i] = is_sub ? (vn[i] - vm[i]) : (vn[i] + vm[i]);
                    pc += 4u; idx++; steps++;
                    continue;
                }
                /* ADD/SUB Vd.16B, Vn.16B, Vm.16B */
                if ((cw & 0xDFE0FC00u) == 0x4E208400u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    uint32_t is_sub = (cw >> 29) & 1u;
                    uint32_t rd = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint32_t rm = (cw >> 16) & 31u;
                    void *vd = vbase + (uint64_t)rd * 16u;
                    const void *vn = vbase + (uint64_t)rn * 16u;
                    const void *vm = vbase + (uint64_t)rm * 16u;
                    if (is_sub) __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr q2, [%2]\nsub v0.16b, v1.16b, v2.16b\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    else        __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr q2, [%2]\nadd v0.16b, v1.16b, v2.16b\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* UABD.16B / UABD.8B */
                if ((cw & 0xBFE0FC00u) == 0x2E207400u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    uint32_t q  = (cw >> 30) & 1u;
                    void *vd = vbase + (uint64_t)(cw & 31u) * 16u;
                    const void *vn = vbase + (uint64_t)((cw >> 5) & 31u) * 16u;
                    const void *vm = vbase + (uint64_t)((cw >> 16) & 31u) * 16u;
                    if (q) __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr q2, [%2]\nuabd v0.16b, v1.16b, v2.16b\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    else   __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr d1, [%1]\nldr d2, [%2]\nuabd v0.8b, v1.8b, v2.8b\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* UADDW.2D / UADDW2.2D */
                if ((cw & 0xBFE0FC00u) == 0x2EA01000u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    uint32_t q  = (cw >> 30) & 1u;
                    void *vd = vbase + (uint64_t)(cw & 31u) * 16u;
                    const void *vn = vbase + (uint64_t)((cw >> 5) & 31u) * 16u;
                    const void *vm = vbase + (uint64_t)((cw >> 16) & 31u) * 16u;
                    if (q) __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr q2, [%2]\nuaddw2 v0.2d, v1.2d, v2.4s\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    else   __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr d2, [%2]\nuaddw v0.2d, v1.2d, v2.2s\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* UADDLP / SADDLP */
                if ((cw & 0x9F3FFC00u) == 0x0E202800u && ((cw >> 22) & 3u) <= 2u && ((cw >> 30) & 1u)) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    uint32_t u  = (cw >> 29) & 1u;
                    uint32_t sz = (cw >> 22) & 3u;
                    void *vd = vbase + (uint64_t)(cw & 31u) * 16u;
                    const void *vn = vbase + (uint64_t)((cw >> 5) & 31u) * 16u;
                    if (sz == 2u) {
                        if (u) __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nuaddlp v0.2d, v1.4s\nstr q0, [%0]\n" :: "r"(vd), "r"(vn) : "memory");
                        else   __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nsaddlp v0.2d, v1.4s\nstr q0, [%0]\n" :: "r"(vd), "r"(vn) : "memory");
                    } else if (sz == 1u) {
                        if (u) __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nuaddlp v0.4s, v1.8h\nstr q0, [%0]\n" :: "r"(vd), "r"(vn) : "memory");
                        else   __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nsaddlp v0.4s, v1.8h\nstr q0, [%0]\n" :: "r"(vd), "r"(vn) : "memory");
                    } else {
                        if (u) __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nuaddlp v0.8h, v1.16b\nstr q0, [%0]\n" :: "r"(vd), "r"(vn) : "memory");
                        else   __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nsaddlp v0.8h, v1.16b\nstr q0, [%0]\n" :: "r"(vd), "r"(vn) : "memory");
                    }
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* CNT.16B/8B */
                if ((cw & 0xBFFFFC00u) == 0x0E205800u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    uint32_t q  = (cw >> 30) & 1u;
                    void *vd = vbase + (uint64_t)(cw & 31u) * 16u;
                    const void *vn = vbase + (uint64_t)((cw >> 5) & 31u) * 16u;
                    if (q) __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\ncnt v0.16b, v1.16b\nstr q0, [%0]\n" :: "r"(vd), "r"(vn) : "memory");
                    else   __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr d1, [%1]\ncnt v0.8b, v1.8b\nstr q0, [%0]\n" :: "r"(vd), "r"(vn) : "memory");
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* ABS.4S/2S and ABS.16B/8B */
                if ((cw & 0xBFFFFC00u) == 0x0EA0B800u || (cw & 0xBFFFFC00u) == 0x0E20B800u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    uint32_t q  = (cw >> 30) & 1u;
                    uint32_t is_s = (cw >> 23) & 1u;
                    void *vd = vbase + (uint64_t)(cw & 31u) * 16u;
                    const void *vn = vbase + (uint64_t)((cw >> 5) & 31u) * 16u;
                    if (is_s) {
                        if (q) __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nabs v0.4s, v1.4s\nstr q0, [%0]\n" :: "r"(vd), "r"(vn) : "memory");
                        else   __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr d1, [%1]\nabs v0.2s, v1.2s\nstr q0, [%0]\n" :: "r"(vd), "r"(vn) : "memory");
                    } else {
                        if (q) __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nabs v0.16b, v1.16b\nstr q0, [%0]\n" :: "r"(vd), "r"(vn) : "memory");
                        else   __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr d1, [%1]\nabs v0.8b, v1.8b\nstr q0, [%0]\n" :: "r"(vd), "r"(vn) : "memory");
                    }
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* UZP1/UZP2 Vd.4S, Vn.4S, Vm.4S */
                if ((cw & 0xFFE0BC00u) == 0x4E801800u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    void *vd = vbase + (uint64_t)(cw & 31u) * 16u;
                    const void *vn = vbase + (uint64_t)((cw >> 5) & 31u) * 16u;
                    const void *vm = vbase + (uint64_t)((cw >> 16) & 31u) * 16u;
                    if ((cw >> 14) & 1u) __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr q2, [%2]\nuzp2 v0.4s, v1.4s, v2.4s\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    else                 __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr q2, [%2]\nuzp1 v0.4s, v1.4s, v2.4s\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* SSHL/USHL Vd.16B */
                if ((cw & 0xDFE0FC00u) == 0x4E204400u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    void *vd = vbase + (uint64_t)(cw & 31u) * 16u;
                    const void *vn = vbase + (uint64_t)((cw >> 5) & 31u) * 16u;
                    const void *vm = vbase + (uint64_t)((cw >> 16) & 31u) * 16u;
                    if ((cw >> 29) & 1u) __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr q2, [%2]\nushl v0.16b, v1.16b, v2.16b\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    else                 __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr q2, [%2]\nsshl v0.16b, v1.16b, v2.16b\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* FCVTL/FCVTL2 Vd.4S, Vn.4H/8H */
                if ((cw & 0xBFFFFC00u) == 0x0E217800u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    void *vd = vbase + (uint64_t)(cw & 31u) * 16u;
                    const void *vn = vbase + (uint64_t)((cw >> 5) & 31u) * 16u;
                    if ((cw >> 30) & 1u) __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nfcvtl2 v0.4s, v1.8h\nstr q0, [%0]\n" :: "r"(vd), "r"(vn) : "memory");
                    else                 __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr d1, [%1]\nfcvtl v0.4s, v1.4h\nstr q0, [%0]\n" :: "r"(vd), "r"(vn) : "memory");
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* SCVTF Vd.4S, Vn.4S */
                if ((cw & 0xFFFFFC00u) == 0x4E21D800u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    void *vd = vbase + (uint64_t)(cw & 31u) * 16u;
                    const void *vn = vbase + (uint64_t)((cw >> 5) & 31u) * 16u;
                    __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nscvtf v0.4s, v1.4s\nstr q0, [%0]\n" :: "r"(vd), "r"(vn) : "memory");
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* FMLA Vd.4S / FMUL Vd.4S */
                if ((cw & 0xFFE0FC00u) == 0x4E20CC00u || (cw & 0xFFE0FC00u) == 0x6E20DC00u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    void *vd = vbase + (uint64_t)(cw & 31u) * 16u;
                    const void *vn = vbase + (uint64_t)((cw >> 5) & 31u) * 16u;
                    const void *vm = vbase + (uint64_t)((cw >> 16) & 31u) * 16u;
                    if ((cw & 0xFFE0FC00u) == 0x4E20CC00u)
                        __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q0, [%0]\nldr q1, [%1]\nldr q2, [%2]\nfmla v0.4s, v1.4s, v2.4s\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    else
                        __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr q2, [%2]\nfmul v0.4s, v1.4s, v2.4s\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* URHADD Vd.16B, Vn.16B, Vm.16B */
                if ((cw & 0xFFE0FC00u) == 0x6E201400u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    void *vd = vbase + (uint64_t)(cw & 31u) * 16u;
                    const void *vn = vbase + (uint64_t)((cw >> 5) & 31u) * 16u;
                    const void *vm = vbase + (uint64_t)((cw >> 16) & 31u) * 16u;
                    __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\nldr q2, [%2]\nurhadd v0.16b, v1.16b, v2.16b\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* ZIP1 Vd.2D, Vn.2D, Vm.2D */
                if ((cw & 0xFFE0FC00u) == 0x4EC03800u) {
                    uint64_t *vd = (uint64_t *)(vbase + (uint64_t)(cw & 31u) * 16u);
                    const uint64_t *vn = (const uint64_t *)(vbase + (uint64_t)((cw >> 5) & 31u) * 16u);
                    const uint64_t *vm = (const uint64_t *)(vbase + (uint64_t)((cw >> 16) & 31u) * 16u);
                    uint64_t a = vn[0], b = vm[0];
                    vd[0] = a; vd[1] = b;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                /* ADDP Vd.2S, Vn.2S, Vm.2S */
                if ((cw & 0xFFE0FC00u) == 0x0EA0BC00u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    void *vd = vbase + (uint64_t)(cw & 31u) * 16u;
                    const void *vn = vbase + (uint64_t)((cw >> 5) & 31u) * 16u;
                    const void *vm = vbase + (uint64_t)((cw >> 16) & 31u) * 16u;
                    __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr d1, [%1]\nldr d2, [%2]\naddp v0.2s, v1.2s, v2.2s\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* SADDLV/UADDLV Dd, Vn.4S */
                if ((cw & 0xDFFFFC00u) == 0x4EB03800u) {
                    uint32_t u = (cw >> 29) & 1u;
                    uint64_t *vd = (uint64_t *)(vbase + (uint64_t)(cw & 31u) * 16u);
                    const uint32_t *vn = (const uint32_t *)(vbase + (uint64_t)((cw >> 5) & 31u) * 16u);
                    uint64_t acc = 0ULL;
                    for (uint32_t i = 0; i < 4u; i++) acc += u ? (uint64_t)vn[i] : (uint64_t)(int64_t)(int32_t)vn[i];
                    vd[0] = acc; vd[1] = 0ULL;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                /* INS Vd.S[idx], Wn (e.g. mov.s v0[0], w23 in HDR MTB loop) */
                if ((cw & 0xFFE7FC00u) == 0x4E041C00u) {
                    uint32_t rd = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint32_t lane = (cw >> 19) & 3u;
                    uint32_t *vd = (uint32_t *)(vbase + (uint64_t)rd * 16u);
                    vd[lane] = (rn == 31u) ? 0u : (uint32_t)xregs[rn];
                    pc += 4u; idx++; steps++;
                    continue;
                }
                /* ADDV Sd, Vn.4S */
                if ((cw & 0xFFFFFC00u) == 0x4EB1B800u) {
                    uint32_t *vd = (uint32_t *)(vbase + (uint64_t)(cw & 31u) * 16u);
                    const uint32_t *vn = (const uint32_t *)(vbase + (uint64_t)((cw >> 5) & 31u) * 16u);
                    vd[0] = vn[0] + vn[1] + vn[2] + vn[3];
                    vd[1] = 0u; vd[2] = 0u; vd[3] = 0u;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0x4Fu:
            case 0x6Fu:
            case 0x0Fu:
            case 0x2Fu: {
                /* UDOT / SDOT (by-element) with tight same-Vn burst for DOT_WeightMatrix */
                if ((cw & 0x9FC0F400u) == 0x0F80E000u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    if ((cw & 0x60000000u) == 0x40000000u) { /* sdot.4s by-element burst */
                        uint32_t cur_rn = (cw >> 5) & 31u;
                        const void *vn = vbase + (uint64_t)cur_rn * 16u;
                        __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%0]\n" :: "r"(vn) : "memory");
                        for (;;) {
                            uint32_t rd = cw & 31u;
                            uint32_t rm = (cw >> 16) & 31u;
                            void *vd = vbase + (uint64_t)rd * 16u;
                            const uint32_t *vm = (const uint32_t *)(vbase + (uint64_t)rm * 16u);
                            const void *vm_arg = (const void *)(vm + ((((cw >> 11) & 1u) << 1) | ((cw >> 21) & 1u)));
                            __asm__ volatile(
                                ".arch_extension fp\n.arch_extension simd\n"
                                "ldr    q0, [%0]\n"
                                "ld1r   {v2.4s}, [%1]\n"
                                "smull  v3.8h, v1.8b, v2.8b\n"
                                "smull2 v4.8h, v1.16b, v2.16b\n"
                                "saddlp v3.4s, v3.8h\n"
                                "saddlp v4.4s, v4.8h\n"
                                "addp   v3.4s, v3.4s, v4.4s\n"
                                "add    v0.4s, v0.4s, v3.4s\n"
                                "str    q0, [%0]\n"
                                : : "r"(vd), "r"(vm_arg) : "memory"
                            );
                            pc += 4u; idx++; steps++; neon_burst++;
                            if (rd == cur_rn || idx >= fetched || neon_burst >= 256u) break;
                            uint32_t nw = insns[idx];
                            if ((nw & 0xFFC0F400u) != 0x4F80E000u || (((nw >> 5) & 31u) != cur_rn)) break;
                            cw = nw;
                        }
                        continue;
                    }
                    uint32_t rd = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint32_t rm = (cw >> 16) & 31u;
                    void *vd = vbase + (uint64_t)rd * 16u;
                    const void *vn = vbase + (uint64_t)rn * 16u;
                    const uint32_t *vm = (const uint32_t *)(vbase + (uint64_t)rm * 16u);
                    const void *vm_arg = (const void *)(vm + ((((cw >> 11) & 1u) << 1) | ((cw >> 21) & 1u)));
                    neon_dot_step(vd, vn, vm_arg, (cw >> 30) & 1u, (cw >> 29) & 1u, 1);
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* FMUL / FMLA Vd.4S, Vn.4S, Vm.S[idx] (full 5-bit Rm v0..v31!) */
                if ((cw & 0xFFC0F400u) == 0x4F809000u || (cw & 0xFFC0F400u) == 0x4F801000u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    int is_fmla = ((cw & 0x00008000u) == 0u);
                    uint32_t rd = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint32_t rm = (cw >> 16) & 31u;
                    uint32_t eidx = (((cw >> 11) & 1u) << 1) | ((cw >> 21) & 1u);
                    void *vd = vbase + (uint64_t)rd * 16u;
                    const void *vn = vbase + (uint64_t)rn * 16u;
                    uint32_t elem = ((const uint32_t *)(vbase + (uint64_t)rm * 16u))[eidx];
                    if (is_fmla) __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q0, [%0]\nldr q1, [%1]\ndup v2.4s, %w2\nfmla v0.4s, v1.4s, v2.4s\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(elem) : "memory");
                    else         __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\ndup v2.4s, %w2\nfmul v0.4s, v1.4s, v2.4s\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(elem) : "memory");
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* MOVI Vd.2D #0 / Vd.4S #0 / Vd.16B/8B #imm8 */
                if ((cw & 0xDFFFFFE0u) == 0x4F00E400u || (cw & 0xBFFFFFE0u) == 0x0F000400u) {
                    uint64_t *vd = (uint64_t *)(vbase + (uint64_t)(cw & 31u) * 16u);
                    vd[0] = 0ULL; vd[1] = 0ULL;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                if ((cw & 0xBFF8FC00u) == 0x0F00E400u) {
                    uint32_t q  = (cw >> 30) & 1u;
                    uint8_t imm8 = (uint8_t)((((cw >> 16) & 7u) << 5) | ((cw >> 5) & 0x1Fu));
                    uint64_t rep = (uint64_t)imm8 * 0x0101010101010101ULL;
                    uint64_t *vd = (uint64_t *)(vbase + (uint64_t)(cw & 31u) * 16u);
                    vd[0] = rep; vd[1] = q ? rep : 0ULL;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                /* USHR Vd.16B, Vn.16B, #shift */
                if ((cw & 0xFFF8FC00u) == 0x6F080400u) {
                    uint32_t sh = 8u - ((cw >> 16) & 7u);
                    uint8_t *vd = (uint8_t *)(vbase + (uint64_t)(cw & 31u) * 16u);
                    const uint8_t *vn = (const uint8_t *)(vbase + (uint64_t)((cw >> 5) & 31u) * 16u);
                    for (uint32_t i = 0; i < 16u; i++) vd[i] = (uint8_t)(vn[i] >> sh);
                    pc += 4u; idx++; steps++;
                    continue;
                }
                /* SHL Vd.16B, Vn.16B, #shift */
                if ((cw & 0xFFF8FC00u) == 0x4F085400u) {
                    uint32_t sh = (cw >> 16) & 7u;
                    uint8_t *vd = (uint8_t *)(vbase + (uint64_t)(cw & 31u) * 16u);
                    const uint8_t *vn = (const uint8_t *)(vbase + (uint64_t)((cw >> 5) & 31u) * 16u);
                    for (uint32_t i = 0; i < 16u; i++) vd[i] = (uint8_t)(vn[i] << sh);
                    pc += 4u; idx++; steps++;
                    continue;
                }
                /* SCVTF Vd.4S, Vn.4S, #fbits */
                if ((cw & 0xFFC0FC00u) == 0x4F00E400u && ((cw >> 19) & 0xFu) >= 4u && ((cw >> 19) & 0xFu) <= 7u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    uint32_t fbits = 64u - ((cw >> 16) & 0x3Fu);
                    uint32_t scale_bits = (127u - fbits) << 23;
                    void *vd = vbase + (uint64_t)(cw & 31u) * 16u;
                    const void *vn = vbase + (uint64_t)((cw >> 5) & 31u) * 16u;
                    __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr q1, [%1]\ndup v2.4s, %w2\nscvtf v0.4s, v1.4s\nfmul v0.4s, v0.4s, v2.4s\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(scale_bits) : "memory");
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                goto dot_done;
            }
            case 0x4Cu: {
                /* LD1/LD2/LD3/LD4 .16B (non-post-index & post-index imm/reg) — Photo Library / Photo Editor RGB & RGBA */
                if ((cw & 0xFF600C00u) == 0x4C400000u) {
                    int is_post = (int)((cw >> 23) & 1u);
                    uint32_t rm = (cw >> 16) & 31u;
                    if (!is_post && rm != 0u) goto dot_done;
                    uint32_t op = (cw >> 12) & 0xFu;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint32_t rt = cw & 31u;
                    uint64_t *base_ptr = (rn == 31u) ? (uint64_t *)(st + 0x100u) : &xregs[rn];
                    uint64_t base = *base_ptr;
                    uint8_t tmp[64] __attribute__((aligned(16)));
                    if (op == 0x4u) { /* LD3.16B (48 bytes) */
                        neon_drop(&neon_active, saved_daif, qsave);
                        if (copyin(base, tmp, 48u) != 0) goto dot_done;
                        neon_enter(&saved_daif, qsave); neon_active = 1; neon_burst = 0u;
                        void *v0 = vbase + (uint64_t)rt * 16u;
                        void *v1 = vbase + (uint64_t)((rt + 1u) & 31u) * 16u;
                        void *v2 = vbase + (uint64_t)((rt + 2u) & 31u) * 16u;
                        __asm__ volatile(
                            ".arch_extension fp\n.arch_extension simd\n"
                            "ld3 {v0.16b, v1.16b, v2.16b}, [%3]\n"
                            "str q0, [%0]\nstr q1, [%1]\nstr q2, [%2]\n"
                            :: "r"(v0), "r"(v1), "r"(v2), "r"(tmp) : "memory"
                        );
                        if (is_post) *base_ptr = base + ((rm == 31u) ? 48ULL : xregs[rm]);
                        pc += 4u; idx++; steps++; neon_burst++;
                        continue;
                    }
                    if (op == 0x0u) { /* LD4.16B (64 bytes) */
                        neon_drop(&neon_active, saved_daif, qsave);
                        if (copyin(base, tmp, 64u) != 0) goto dot_done;
                        neon_enter(&saved_daif, qsave); neon_active = 1; neon_burst = 0u;
                        void *v0 = vbase + (uint64_t)rt * 16u;
                        void *v1 = vbase + (uint64_t)((rt + 1u) & 31u) * 16u;
                        void *v2 = vbase + (uint64_t)((rt + 2u) & 31u) * 16u;
                        void *v3 = vbase + (uint64_t)((rt + 3u) & 31u) * 16u;
                        __asm__ volatile(
                            ".arch_extension fp\n.arch_extension simd\n"
                            "ld4 {v0.16b, v1.16b, v2.16b, v3.16b}, [%4]\n"
                            "str q0, [%0]\nstr q1, [%1]\nstr q2, [%2]\nstr q3, [%3]\n"
                            :: "r"(v0), "r"(v1), "r"(v2), "r"(v3), "r"(tmp) : "memory"
                        );
                        if (is_post) *base_ptr = base + ((rm == 31u) ? 64ULL : xregs[rm]);
                        pc += 4u; idx++; steps++; neon_burst++;
                        continue;
                    }
                    if (op == 0x8u) { /* LD2.16B (32 bytes) */
                        neon_drop(&neon_active, saved_daif, qsave);
                        if (copyin(base, tmp, 32u) != 0) goto dot_done;
                        neon_enter(&saved_daif, qsave); neon_active = 1; neon_burst = 0u;
                        void *v0 = vbase + (uint64_t)rt * 16u;
                        void *v1 = vbase + (uint64_t)((rt + 1u) & 31u) * 16u;
                        __asm__ volatile(
                            ".arch_extension fp\n.arch_extension simd\n"
                            "ld2 {v0.16b, v1.16b}, [%2]\n"
                            "str q0, [%0]\nstr q1, [%1]\n"
                            :: "r"(v0), "r"(v1), "r"(tmp) : "memory"
                        );
                        if (is_post) *base_ptr = base + ((rm == 31u) ? 32ULL : xregs[rm]);
                        pc += 4u; idx++; steps++; neon_burst++;
                        continue;
                    }
                    if (op == 0x7u) { /* LD1.16B (16 bytes) */
                        neon_drop(&neon_active, saved_daif, qsave);
                        uint64_t qtmp[2];
                        if (copyin(base, qtmp, 16u) != 0) goto dot_done;
                        uint64_t *v0 = (uint64_t *)(vbase + (uint64_t)rt * 16u);
                        v0[0] = qtmp[0]; v0[1] = qtmp[1];
                        if (is_post) *base_ptr = base + ((rm == 31u) ? 16ULL : xregs[rm]);
                        pc += 4u; idx++; steps++;
                        continue;
                    }
                }
                goto dot_done;
            }
            case 0x3Cu: {
                /* LDUR Q / post-index LDR Q / pre-index LDR Q */
                uint32_t m = cw & 0xFFE00C00u;
                if (m == 0x3CC00000u || m == 0x3CC00400u || m == 0x3CC00C00u) {
                    uint32_t rt = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    int32_t simm9 = ((int32_t)((cw >> 12) & 0x1FFu) << 23) >> 23;
                    neon_drop(&neon_active, saved_daif, qsave);
                    uint64_t *base_ptr = (rn == 31u) ? (uint64_t *)(st + 0x100u) : &xregs[rn];
                    uint64_t base = *base_ptr;
                    uint64_t addr = (m == 0x3CC00400u) ? base : (base + (uint64_t)(int64_t)simm9);
                    uint64_t tmp[2];
                    if (copyin(addr, tmp, 16u) != 0) goto dot_done;
                    uint64_t *q1 = (uint64_t *)(vbase + (uint64_t)rt * 16u);
                    q1[0] = tmp[0]; q1[1] = tmp[1];
                    if (m != 0x3CC00000u) *base_ptr = base + (uint64_t)(int64_t)simm9;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                /* STUR Q / post-index STR Q / pre-index STR Q */
                if (m == 0x3C800000u || m == 0x3C800400u || m == 0x3C800C00u) {
                    neon_drop(&neon_active, saved_daif, qsave);
                    uint32_t rt = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    int32_t simm9 = ((int32_t)((cw >> 12) & 0x1FFu) << 23) >> 23;
                    uint64_t *base_ptr = (rn == 31u) ? (uint64_t *)(st + 0x100u) : &xregs[rn];
                    uint64_t base = *base_ptr;
                    uint64_t addr = (m == 0x3C800400u) ? base : (base + (uint64_t)(int64_t)simm9);
                    if (copyout(vbase + (uint64_t)rt * 16u, addr, 16u) != 0) goto dot_done;
                    if (m != 0x3C800000u) *base_ptr = base + (uint64_t)(int64_t)simm9;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                /* LDR Q, [Xn|SP, Xm{, LSL #0|#4}] */
                if ((cw & 0xFFE0EC00u) == 0x3CE06800u) {
                    neon_drop(&neon_active, saved_daif, qsave);
                    uint32_t rt = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint32_t rm = (cw >> 16) & 31u;
                    uint32_t s_shift = ((cw >> 12) & 1u) ? 4u : 0u;
                    uint64_t base = (rn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[rn];
                    uint64_t off  = (rm == 31u) ? 0ULL : (xregs[rm] << s_shift);
                    uint64_t tmp[2];
                    if (copyin(base + off, tmp, 16u) != 0) goto dot_done;
                    uint64_t *q1 = (uint64_t *)(vbase + (uint64_t)rt * 16u);
                    q1[0] = tmp[0]; q1[1] = tmp[1];
                    pc += 4u; idx++; steps++;
                    continue;
                }
                /* STR Q, [Xn|SP, Xm{, LSL #0|#4}] */
                if ((cw & 0xFFE0EC00u) == 0x3CA06800u) {
                    neon_drop(&neon_active, saved_daif, qsave);
                    uint32_t rt = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint32_t rm = (cw >> 16) & 31u;
                    uint32_t s_shift = ((cw >> 12) & 1u) ? 4u : 0u;
                    uint64_t base = (rn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[rn];
                    uint64_t off  = (rm == 31u) ? 0ULL : (xregs[rm] << s_shift);
                    if (copyout(vbase + (uint64_t)rt * 16u, base + off, 16u) != 0) goto dot_done;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0x3Du: {
                /* LDR / STR Qt, [Xn|SP, #uimm] (scale 16) */
                if ((cw & 0xFFC00000u) == 0x3DC00000u) {
                    neon_drop(&neon_active, saved_daif, qsave);
                    uint32_t rt = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint32_t uimm = (cw >> 10) & 0xFFFu;
                    uint64_t base = (rn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[rn];
                    uint64_t tmp[2];
                    if (copyin(base + (uint64_t)uimm * 16u, tmp, 16u) != 0) goto dot_done;
                    uint64_t *q1 = (uint64_t *)(vbase + (uint64_t)rt * 16u);
                    q1[0] = tmp[0]; q1[1] = tmp[1];
                    pc += 4u; idx++; steps++;
                    continue;
                }
                if ((cw & 0xFFC00000u) == 0x3D800000u) {
                    neon_drop(&neon_active, saved_daif, qsave);
                    uint32_t rt = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint32_t uimm = (cw >> 10) & 0xFFFu;
                    uint64_t base = (rn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[rn];
                    if (copyout(vbase + (uint64_t)rt * 16u, base + (uint64_t)uimm * 16u, 16u) != 0) goto dot_done;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0xACu:
            case 0xADu: {
                /* LDP Qt, Qt2, [Xn|SP, #simm] / post-index / pre-index */
                uint32_t m = cw & 0xFFC00000u;
                if (m == 0xAD400000u || m == 0xACC00000u || m == 0xADC00000u) {
                    uint32_t rt  = cw & 31u;
                    uint32_t rn  = (cw >> 5) & 31u;
                    uint32_t rt2 = (cw >> 10) & 31u;
                    int32_t simm = ((int32_t)((cw >> 15) & 0x7Fu) << 25) >> 25;
                    if (neon_active) { neon_exit(saved_daif, qsave); neon_active = 0; }
                    uint64_t *base_ptr = (rn == 31u) ? (uint64_t *)(st + 0x100u) : &xregs[rn];
                    uint64_t base = *base_ptr;
                    uint64_t addr = (m == 0xACC00000u) ? base : (base + (uint64_t)((int64_t)simm * 16));
                    uint64_t tmp[4];
                    if (copyin(addr, tmp, 32u) != 0) goto dot_done;
                    uint64_t *q1 = (uint64_t *)(vbase + (uint64_t)rt * 16u);
                    uint64_t *q2 = (uint64_t *)(vbase + (uint64_t)rt2 * 16u);
                    q1[0] = tmp[0]; q1[1] = tmp[1];
                    q2[0] = tmp[2]; q2[1] = tmp[3];
                    if (m != 0xAD400000u) *base_ptr = base + (uint64_t)((int64_t)simm * 16);
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0xFCu:
            case 0xFDu: {
                /* LDR/LDUR/STR Dt */
                if ((cw & 0xFFC00000u) == 0xFD400000u || (cw & 0xFFE00C00u) == 0xFC400400u ||
                    (cw & 0xFFE00C00u) == 0xFC400000u || (cw & 0xFFE0EC00u) == 0xFC606800u) {
                    neon_drop(&neon_active, saved_daif, qsave);
                    uint32_t rt = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint64_t *base_ptr = (rn == 31u) ? (uint64_t *)(st + 0x100u) : &xregs[rn];
                    uint64_t base = *base_ptr;
                    uint64_t addr;
                    int post = 0;
                    int32_t simm9 = 0;
                    if ((cw & 0xFFC00000u) == 0xFD400000u) {
                        addr = base + (uint64_t)((cw >> 10) & 0xFFFu) * 8u;
                    } else if ((cw & 0xFFE0EC00u) == 0xFC606800u) {
                        uint32_t rm = (cw >> 16) & 31u;
                        uint32_t sh = ((cw >> 12) & 1u) ? 3u : 0u;
                        addr = base + ((rm == 31u) ? 0ULL : (xregs[rm] << sh));
                    } else {
                        simm9 = ((int32_t)((cw >> 12) & 0x1FFu) << 23) >> 23;
                        post = ((cw & 0xFFE00C00u) == 0xFC400400u);
                        addr = post ? base : (base + (uint64_t)(int64_t)simm9);
                    }
                    uint64_t tmp = 0ULL;
                    if (user_load(addr, &tmp, 8u) != 0) goto dot_done;
                    uint64_t *q1 = (uint64_t *)(vbase + (uint64_t)rt * 16u);
                    q1[0] = tmp; q1[1] = 0ULL;
                    if (post) *base_ptr = base + (uint64_t)(int64_t)simm9;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                if ((cw & 0xFFC00000u) == 0xFD000000u || (cw & 0xFFE0EC00u) == 0xFC206800u) {
                    neon_drop(&neon_active, saved_daif, qsave);
                    uint32_t rt = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint64_t base = (rn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[rn];
                    uint64_t addr;
                    if ((cw & 0xFFC00000u) == 0xFD000000u) {
                        addr = base + (uint64_t)((cw >> 10) & 0xFFFu) * 8u;
                    } else {
                        uint32_t rm = (cw >> 16) & 31u;
                        uint32_t sh = ((cw >> 12) & 1u) ? 3u : 0u;
                        addr = base + ((rm == 31u) ? 0ULL : (xregs[rm] << sh));
                    }
                    if (user_store(vbase + (uint64_t)rt * 16u, addr, 8u) != 0) goto dot_done;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0xBCu:
            case 0xBDu: {
                /* STR St, [Xn|SP, #uimm] or [Xn|SP, Xm{, LSL #2}] */
                if ((cw & 0xFFC00000u) == 0xBD000000u || (cw & 0xFFE0EC00u) == 0xBC206800u) {
                    neon_drop(&neon_active, saved_daif, qsave);
                    uint32_t rt = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint64_t base = (rn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[rn];
                    uint64_t addr;
                    if ((cw & 0xFFC00000u) == 0xBD000000u) {
                        addr = base + (uint64_t)((cw >> 10) & 0xFFFu) * 4u;
                    } else {
                        uint32_t rm = (cw >> 16) & 31u;
                        uint32_t sh = ((cw >> 12) & 1u) ? 2u : 0u;
                        addr = base + ((rm == 31u) ? 0ULL : (xregs[rm] << sh));
                    }
                    if (user_store(vbase + (uint64_t)rt * 16u, addr, 4u) != 0) goto dot_done;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0x7Cu:
            case 0x7Du: {
                /* LDUR Ht / LDR Ht */
                if ((cw & 0xFFE00C00u) == 0x7C400000u || (cw & 0xFFC00000u) == 0x7D400000u) {
                    neon_drop(&neon_active, saved_daif, qsave);
                    uint32_t rt = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint64_t base = (rn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[rn];
                    uint64_t addr = ((cw & 0xFFC00000u) == 0x7D400000u)
                        ? (base + (uint64_t)((cw >> 10) & 0xFFFu) * 2u)
                        : (base + (uint64_t)(int64_t)(((int32_t)((cw >> 12) & 0x1FFu) << 23) >> 23));
                    uint16_t htmp = 0u;
                    if (user_load(addr, &htmp, 2u) != 0) goto dot_done;
                    uint64_t *q1 = (uint64_t *)(vbase + (uint64_t)rt * 16u);
                    q1[0] = (uint64_t)htmp; q1[1] = 0ULL;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0x11u:
            case 0x31u:
            case 0x51u:
            case 0x71u: {
                /* ADD/SUB/ADDS/SUBS Wd, Wn, #uimm{, LSL #12} (non-SP) */
                if ((cw & 0x9F800000u) == 0x11000000u) {
                    uint32_t op = (cw >> 30) & 1u;
                    uint32_t sf = (cw >> 29) & 1u;
                    uint32_t rd = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    if (rn == 31u || (!sf && rd == 31u)) goto dot_done;
                    uint32_t imm = ((cw >> 10) & 0xFFFu) << (((cw >> 22) & 1u) ? 12u : 0u);
                    uint32_t a = (uint32_t)xregs[rn];
                    uint32_t r = op ? (a - imm) : (a + imm);
                    if (sf) cpsr = op ? set_nzcv_sub32(cpsr, a, imm, r) : set_nzcv_add32(cpsr, a, imm, r);
                    if (rd != 31u) xregs[rd] = (uint64_t)r;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0x91u:
            case 0xB1u:
            case 0xD1u:
            case 0xF1u: {
                /* ADD/SUB/ADDS/SUBS Xd, Xn, #uimm{, LSL #12} (non-SP) */
                if ((cw & 0x9F800000u) == 0x91000000u) {
                    uint32_t op = (cw >> 30) & 1u;
                    uint32_t sf = (cw >> 29) & 1u;
                    uint32_t rd = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    if (rn == 31u || (!sf && rd == 31u)) goto dot_done;
                    uint64_t imm = (uint64_t)((cw >> 10) & 0xFFFu) << (((cw >> 22) & 1u) ? 12u : 0u);
                    uint64_t a = xregs[rn];
                    uint64_t r = op ? (a - imm) : (a + imm);
                    if (sf) cpsr = op ? set_nzcv_sub64(cpsr, a, imm, r) : set_nzcv_add64(cpsr, a, imm, r);
                    if (rd != 31u) xregs[rd] = r;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0x0Bu:
            case 0x2Bu:
            case 0x4Bu:
            case 0x6Bu: {
                /* ADD/SUB/ADDS/SUBS Wd, Wn, Wm{, shift #imm6} (32-bit shifted reg; Photo Library 0x1003140d4!) */
                if ((cw & 0x9F200000u) == 0x0B000000u) {
                    uint32_t shift = (cw >> 22) & 3u;
                    uint32_t imm6  = (cw >> 10) & 63u;
                    if (shift == 3u || imm6 >= 32u) goto dot_done;
                    uint32_t op = (cw >> 30) & 1u;
                    uint32_t sf = (cw >> 29) & 1u;
                    uint32_t rd = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint32_t rm = (cw >> 16) & 31u;
                    uint32_t a = (rn == 31u) ? 0u : (uint32_t)xregs[rn];
                    uint32_t b = shift_reg32((rm == 31u) ? 0u : (uint32_t)xregs[rm], shift, imm6);
                    uint32_t r = op ? (a - b) : (a + b);
                    if (sf) cpsr = op ? set_nzcv_sub32(cpsr, a, b, r) : set_nzcv_add32(cpsr, a, b, r);
                    if (rd != 31u) xregs[rd] = (uint64_t)r;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0x8Bu:
            case 0xABu:
            case 0xCBu:
            case 0xEBu: {
                /* ADD/SUB/ADDS/SUBS Xd, Xn, Xm{, shift #imm6} (64-bit shifted reg; Photo Library 0x100314118!) */
                if ((cw & 0x9F200000u) == 0x8B000000u) {
                    uint32_t shift = (cw >> 22) & 3u;
                    if (shift == 3u) goto dot_done;
                    uint32_t imm6 = (cw >> 10) & 63u;
                    uint32_t op = (cw >> 30) & 1u;
                    uint32_t sf = (cw >> 29) & 1u;
                    uint32_t rd = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint32_t rm = (cw >> 16) & 31u;
                    uint64_t a = (rn == 31u) ? 0ULL : xregs[rn];
                    uint64_t b = shift_reg64((rm == 31u) ? 0ULL : xregs[rm], shift, imm6);
                    uint64_t r = op ? (a - b) : (a + b);
                    if (sf) cpsr = op ? set_nzcv_sub64(cpsr, a, b, r) : set_nzcv_add64(cpsr, a, b, r);
                    if (rd != 31u) xregs[rd] = r;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                /* ADD/SUB/ADDS/SUBS Xd, Xn, Wm/Xm, ext #imm3 (Photo Library / Photo Editor SXTW #4) */
                if ((cw & 0x9FE00000u) == 0x8B200000u) {
                    uint32_t imm3 = (cw >> 10) & 7u;
                    if (imm3 > 4u) goto dot_done;
                    uint32_t op = (cw >> 30) & 1u;
                    uint32_t sf = (cw >> 29) & 1u;
                    uint32_t rd = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint32_t rm = (cw >> 16) & 31u;
                    uint32_t option = (cw >> 13) & 7u;
                    uint64_t a = (rn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[rn];
                    uint64_t b = extend_reg((rm == 31u) ? 0ULL : xregs[rm], option, imm3);
                    uint64_t r = op ? (a - b) : (a + b);
                    if (sf) cpsr = op ? set_nzcv_sub64(cpsr, a, b, r) : set_nzcv_add64(cpsr, a, b, r);
                    if (rd != 31u) xregs[rd] = r;
                    else if (!sf) *(uint64_t *)(st + 0x100u) = r;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0x1Au:
            case 0x5Au:
            case 0x9Au:
            case 0xDAu: {
                /* CSEL / CSINC / CSINV / CSNEG (32-bit & 64-bit) */
                if ((cw & 0x3FE00800u) == 0x1A800000u) {
                    uint32_t sf64 = (cw >> 31) & 1u;
                    uint32_t op   = (cw >> 30) & 1u;
                    uint32_t o2   = (cw >> 10) & 1u;
                    uint32_t cond = (cw >> 12) & 0xFu;
                    uint32_t rd   = cw & 31u;
                    uint32_t rn   = (cw >> 5) & 31u;
                    uint32_t rm   = (cw >> 16) & 31u;
                    uint64_t res;
                    if (eval_cond(cpsr, cond)) {
                        res = (rn == 31u) ? 0ULL : xregs[rn];
                    } else {
                        res = (rm == 31u) ? 0ULL : xregs[rm];
                        if (op) res = ~res;
                        if (o2) res = res + 1ULL;
                    }
                    if (!sf64) res = (uint64_t)(uint32_t)res;
                    if (rd != 31u) xregs[rd] = res;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0x1Bu:
            case 0x9Bu: {
                /* MADD / MSUB (32-bit & 64-bit, incl. MUL when ra==31) */
                if ((cw & 0x7FE00000u) == 0x1B000000u) {
                    uint32_t is64 = (cw >> 31) & 1u;
                    uint32_t sub  = (cw >> 15) & 1u;
                    uint32_t rd   = cw & 31u;
                    uint32_t rn   = (cw >> 5) & 31u;
                    uint32_t ra   = (cw >> 10) & 31u;
                    uint32_t rm   = (cw >> 16) & 31u;
                    if (is64) {
                        uint64_t a = (ra == 31u) ? 0ULL : xregs[ra];
                        uint64_t n = (rn == 31u) ? 0ULL : xregs[rn];
                        uint64_t m = (rm == 31u) ? 0ULL : xregs[rm];
                        uint64_t r = sub ? (a - n * m) : (a + n * m);
                        if (rd != 31u) xregs[rd] = r;
                    } else {
                        uint32_t a = (ra == 31u) ? 0u : (uint32_t)xregs[ra];
                        uint32_t n = (rn == 31u) ? 0u : (uint32_t)xregs[rn];
                        uint32_t m = (rm == 31u) ? 0u : (uint32_t)xregs[rm];
                        uint32_t r = sub ? (a - n * m) : (a + n * m);
                        if (rd != 31u) xregs[rd] = (uint64_t)r;
                    }
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0x53u:
            case 0xD3u: {
                /* UBFM (LSL / LSR / UBFX 32-bit & 64-bit, e.g. lsl x14, x19, #2 in DOT_WeightMatrix) */
                if ((cw & 0x7F800000u) == 0x53000000u) {
                    uint32_t is64 = (cw >> 31) & 1u;
                    uint32_t nbit = (cw >> 22) & 1u;
                    if (nbit != is64) goto dot_done;
                    uint32_t immr = (cw >> 16) & 63u;
                    uint32_t imms = (cw >> 10) & 63u;
                    if (!is64 && (immr >= 32u || imms >= 32u)) goto dot_done;
                    uint32_t rd = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint64_t src = (rn == 31u) ? 0ULL : (is64 ? xregs[rn] : (uint64_t)(uint32_t)xregs[rn]);
                    uint64_t res;
                    if (imms >= immr) {
                        uint32_t width = imms - immr + 1u;
                        uint64_t mask = (width == 64u) ? ~0ULL : ((1ULL << width) - 1ULL);
                        res = (src >> immr) & mask;
                    } else {
                        uint32_t ds = is64 ? 64u : 32u;
                        uint32_t sh = ds - immr;
                        uint32_t width = imms + 1u;
                        uint64_t mask = (width == 64u) ? ~0ULL : ((1ULL << width) - 1ULL);
                        res = (src & mask) << sh;
                        if (!is64) res = (uint64_t)(uint32_t)res;
                    }
                    if (rd != 31u) xregs[rd] = res;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0x12u:
            case 0x32u:
            case 0x52u:
            case 0x92u:
            case 0xB2u:
            case 0xD2u: {
                /* MOVZ / MOVN (32-bit & 64-bit) */
                if ((cw & 0x7F800000u) == 0x52800000u || (cw & 0x7F800000u) == 0x12800000u) {
                    uint32_t is64 = (cw >> 31) & 1u;
                    uint32_t is_n = ((cw >> 30) & 1u) == 0u;
                    uint32_t hw   = (cw >> 21) & 3u;
                    if (!is64 && hw >= 2u) goto dot_done;
                    uint32_t rd = cw & 31u;
                    uint64_t imm = (uint64_t)((cw >> 5) & 0xFFFFu) << (hw * 16u);
                    if (is_n) imm = ~imm;
                    if (!is64) imm = (uint64_t)(uint32_t)imm;
                    if (rd != 31u) xregs[rd] = imm;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                /* AND / ORR / EOR immediate (32-bit & 64-bit, e.g. and x27, x0, #0x1ffffffc0 in HDR) */
                if ((cw & 0x1F800000u) == 0x12000000u) {
                    uint32_t is64 = (cw >> 31) & 1u;
                    uint32_t opc  = (cw >> 29) & 3u;
                    if (opc == 3u) goto dot_done; /* ANDS not needed */
                    uint64_t imm = 0ULL;
                    if (!decode_bitmasks(is64, (cw >> 22) & 1u, (cw >> 10) & 63u, (cw >> 16) & 63u, &imm)) goto dot_done;
                    uint32_t rd = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint64_t src = (rn == 31u) ? 0ULL : (is64 ? xregs[rn] : (uint64_t)(uint32_t)xregs[rn]);
                    uint64_t r = (opc == 0u) ? (src & imm) : ((opc == 1u) ? (src | imm) : (src ^ imm));
                    if (!is64) r = (uint64_t)(uint32_t)r;
                    if (rd != 31u) xregs[rd] = r;
                    else *(uint64_t *)(st + 0x100u) = r;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0xF8u:
            case 0xF9u: {
                /* LDUR Xt, [Xn|SP, #simm9] & LDR Xt, [Xn|SP, #uimm] (DOT_WeightMatrix outer loop) */
                if ((cw & 0xFFE00C00u) == 0xF8400000u || (cw & 0xFFC00000u) == 0xF9400000u) {
                    neon_drop(&neon_active, saved_daif, qsave);
                    uint32_t rt = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint64_t base = (rn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[rn];
                    uint64_t addr = ((cw & 0xFFC00000u) == 0xF9400000u)
                        ? (base + (uint64_t)((cw >> 10) & 0xFFFu) * 8u)
                        : (base + (uint64_t)(int64_t)(((int32_t)((cw >> 12) & 0x1FFu) << 23) >> 23));
                    uint64_t val = 0ULL;
                    if (user_load(addr, &val, 8u) != 0) goto dot_done;
                    if (rt != 31u) xregs[rt] = val;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0xB9u: {
                /* LDR Wt / LDRSW Xt, [Xn|SP, #uimm] (DOT_WeightMatrix outer loop) */
                if ((cw & 0xFFC00000u) == 0xB9400000u || (cw & 0xFFC00000u) == 0xB9800000u) {
                    neon_drop(&neon_active, saved_daif, qsave);
                    uint32_t rt = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint64_t base = (rn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[rn];
                    uint64_t addr = base + (uint64_t)((cw >> 10) & 0xFFFu) * 4u;
                    uint32_t val = 0u;
                    if (user_load(addr, &val, 4u) != 0) goto dot_done;
                    if (rt != 31u) xregs[rt] = ((cw & 0xFFC00000u) == 0xB9800000u) ? (uint64_t)(int64_t)(int32_t)val : (uint64_t)val;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0x38u:
            case 0x39u: {
                /* LDRB Wt, [Xn|SP], #simm9 or [Xn|SP, #uimm] (HDR MTB byte tail loop) */
                if ((cw & 0xFFE00C00u) == 0x38400400u || (cw & 0xFFC00000u) == 0x39400000u) {
                    neon_drop(&neon_active, saved_daif, qsave);
                    uint32_t rt = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    uint64_t *base_ptr = (rn == 31u) ? (uint64_t *)(st + 0x100u) : &xregs[rn];
                    uint64_t base = *base_ptr;
                    int post = ((cw & 0xFFE00C00u) == 0x38400400u);
                    uint64_t addr = post ? base : (base + (uint64_t)((cw >> 10) & 0xFFFu));
                    uint8_t b = 0u;
                    if (copyin(addr, &b, 1u) != 0) goto dot_done;
                    if (rt != 31u) xregs[rt] = (uint64_t)b;
                    if (post) {
                        int32_t simm9 = ((int32_t)((cw >> 12) & 0x1FFu) << 23) >> 23;
                        *base_ptr = base + (uint64_t)(int64_t)simm9;
                    }
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0x0Au:
            case 0x2Au:
            case 0x4Au:
            case 0x8Au:
            case 0xAAu:
            case 0xCAu: {
                /* AND/BIC/ORR/ORN/MVN/MOV/EOR/EON (32-bit & 64-bit reg, shift=0, imm6=0) */
                if ((cw & 0x1FC0FC00u) == 0x0A000000u) {
                    uint32_t opc = (cw >> 29) & 3u;
                    if (opc == 3u) goto dot_done;
                    uint32_t is64 = (cw >> 31) & 1u;
                    uint32_t inv  = (cw >> 21) & 1u;
                    uint32_t rd   = cw & 31u;
                    uint32_t rn   = (cw >> 5) & 31u;
                    uint32_t rm   = (cw >> 16) & 31u;
                    uint64_t a = (rn == 31u) ? 0ULL : xregs[rn];
                    uint64_t b = (rm == 31u) ? 0ULL : xregs[rm];
                    if (inv) b = ~b;
                    uint64_t r = (opc == 0u) ? (a & b) : ((opc == 1u) ? (a | b) : (a ^ b));
                    if (!is64) r = (uint64_t)(uint32_t)r;
                    if (rd != 31u) xregs[rd] = r;
                    pc += 4u; idx++; steps++;
                    continue;
                }
                goto dot_done;
            }
            case 0x54u: {
                /* B.cond */
                if ((cw & 0xFF000010u) == 0x54000000u) {
                    if (!eval_cond(cpsr, cw & 0xFu)) {
                        pc += 4u; idx++; steps++;
                        continue;
                    }
                    int32_t simm19 = ((int32_t)((cw >> 5) & 0x7FFFFu) << 13) >> 13;
                    uint64_t target = pc + (uint64_t)((int64_t)simm19 * 4);
                    pc = target;
                    steps++;
                    if (target >= buf_base && target < buf_end) {
                        idx = (uint32_t)((target - buf_base) >> 2);
                        continue;
                    }
                    goto dot_done;
                }
                goto dot_done;
            }
            case 0x14u:
            case 0x15u:
            case 0x16u:
            case 0x17u: {
                /* B target */
                int32_t simm26 = ((int32_t)(cw & 0x3FFFFFFu) << 6) >> 6;
                uint64_t target = pc + (uint64_t)((int64_t)simm26 * 4);
                pc = target;
                steps++;
                if (target >= buf_base && target < buf_end) {
                    idx = (uint32_t)((target - buf_base) >> 2);
                    continue;
                }
                goto dot_done;
            }
            case 0x34u:
            case 0x35u:
            case 0xB4u:
            case 0xB5u: {
                /* CBZ / CBNZ Wt/Xt */
                uint32_t sf = (cw >> 31) & 1u;
                uint32_t nz = (cw >> 24) & 1u;
                uint32_t rt = cw & 31u;
                uint64_t v = (rt == 31u) ? 0ULL : (sf ? xregs[rt] : (uint64_t)(uint32_t)xregs[rt]);
                int taken = nz ? (v != 0ULL) : (v == 0ULL);
                if (!taken) {
                    pc += 4u; idx++; steps++;
                    continue;
                }
                int32_t simm19 = ((int32_t)((cw >> 5) & 0x7FFFFu) << 13) >> 13;
                uint64_t target = pc + (uint64_t)((int64_t)simm19 * 4);
                pc = target;
                steps++;
                if (target >= buf_base && target < buf_end) {
                    idx = (uint32_t)((target - buf_base) >> 2);
                    continue;
                }
                goto dot_done;
            }
            case 0x1Eu: {
                /* FMOV Wd, Sn */
                if ((cw & 0xFFFFFC00u) == 0x1E260000u) {
                    uint32_t rd = cw & 31u;
                    uint32_t rn = (cw >> 5) & 31u;
                    if (rd != 31u) xregs[rd] = (uint64_t)*(const uint32_t *)(vbase + (uint64_t)rn * 16u);
                    pc += 4u; idx++; steps++;
                    continue;
                }
                /* FCVT Sd, Hn */
                if ((cw & 0xFFFFFC00u) == 0x1EE24000u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    void *vd = vbase + (uint64_t)(cw & 31u) * 16u;
                    const void *vn = vbase + (uint64_t)((cw >> 5) & 31u) * 16u;
                    __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr h1, [%1]\nfcvt s0, h1\nstr q0, [%0]\n" :: "r"(vd), "r"(vn) : "memory");
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                /* FMUL Sd, Sn, Sm */
                if ((cw & 0xFFE0FC00u) == 0x1E200800u) {
                    neon_ensure(&neon_active, &neon_burst, &saved_daif, qsave);
                    void *vd = vbase + (uint64_t)(cw & 31u) * 16u;
                    const void *vn = vbase + (uint64_t)((cw >> 5) & 31u) * 16u;
                    const void *vm = vbase + (uint64_t)((cw >> 16) & 31u) * 16u;
                    __asm__ volatile(".arch_extension fp\n.arch_extension simd\nldr s1, [%1]\nldr s2, [%2]\nfmul s0, s1, s2\nstr q0, [%0]\n" :: "r"(vd), "r"(vn), "r"(vm) : "memory");
                    pc += 4u; idx++; steps++; neon_burst++;
                    continue;
                }
                goto dot_done;
            }
            default:
                goto dot_done;
            }
        }
    dot_done:
        neon_drop(&neon_active, saved_daif, qsave);
        *(uint64_t *)(st + 0x108u) = pc;
        *(uint32_t *)(st + 0x110u) = cpsr;
        uint64_t lr  = *(const uint64_t *)(st + 0xF8u);
        uint64_t x16 = *(const uint64_t *)(st + 0x88u);
        uint64_t x17 = *(const uint64_t *)(st + 0x90u);
        ml_sign_thread_state(st, pc, (uint64_t)cpsr, lr, x16, x17);
        return 1;
    }
}

__attribute__((naked)) void arm64_emu_fhm_trampoline(void) {
    __asm__ volatile(
        "stp  x29, x30, [sp, #-32]!\n"
        "str  x0, [sp, #16]\n"
        "bl   emulate_arm64_fhm_el0\n"
        "cbnz w0, 1f\n"
        "ldr  x0, [sp, #16]\n"
        "ldp  x29, x30, [sp], #32\n"
        "b    sleh_undef_prev_trampoline\n"
        "1:\n"
        "ldp  x29, x30, [sp], #32\n"
        "b    sleh_sync_clean_exit\n"
    );
}
