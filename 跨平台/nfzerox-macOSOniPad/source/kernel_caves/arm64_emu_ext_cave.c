/*
 * arm64_emu_ext_cave.c — Secondary EL0 ARMv8.5+ instruction emulator cave
 *
 * macos_compat_cave.c is pinned to a 0x2FC0-byte slot in
 * com.apple.kernel.__TEXT_EXEC; this companion cave occupies a separate zero
 * run in the same segment and runs right before sleh_undef_emulate_trampoline
 * on EC=0x00 traps.
 *
 * Currently emulates:
 *   - FEAT_FRINTTS (ARMv8.5-A): FRINT32Z, FRINT32X, FRINT64Z, FRINT64X
 *     (scalar single/double and AdvSIMD 2S/4S/2D), emitted unconditionally by
 *     macOS arm64e JavaScriptCore JIT (DFG/FTL/B3) and absent on ARMv8.3-A.
 *   - FEAT_SHA512 (ARMv8.2-A): SHA512H, SHA512H2, SHA512SU0, SHA512SU1,
 *     emitted unconditionally by M1-baseline macOS arm64 crypto runtimes
 *     (Chrome BoringSSL, Node/Raycast native addons) and absent on ARMv8.3-A.
 *   - FEAT_LRCPC2 (ARMv8.4-A), aligned LDAPUR* and 32/64-bit STLUR only. They are
 *     single-copy atomic, but copyin()/copyout() go byte by byte below 16 bytes, and
 *     another core then sees half of a pointer. Everything else, MAP_JIT memory
 *     included, is left to macos_compat_cave.c.
 *
 * Compiled with -mgeneral-regs-only -Oz (no FP/SIMD register usage in EL1).
 */

#include <stdint.h>

extern int copyin(uint64_t uaddr, void *kaddr, uint64_t len);
extern int copyin_atomic32(uint64_t uaddr, uint32_t *val);
extern int copyin_atomic64(uint64_t uaddr, uint64_t *val);
extern int copyout_atomic32(uint32_t val, uint64_t uaddr);
extern int copyout_atomic64(uint64_t val, uint64_t uaddr);
extern void ml_sign_thread_state(void *st, uint64_t pc, uint64_t cpsr,
                                 uint64_t lr, uint64_t x16, uint64_t x17);
extern int jit_patch_insn(uint64_t pc, uint32_t insn);
extern void sleh_undef_prev_trampoline(void);
extern void sleh_sync_clean_exit(void);

/* Round IEEE-754 binary32 (is_f64=0) or binary64 (is_f64=1) to integer per
 * ARMv8.5-A FPRoundIntN(op, N, rmode):
 *   - N is 32 (is_64=0) or 64 (is_64=1).
 *   - rm is 0=RN (ties to even), 1=RP (+inf), 2=RM (-inf), 3=RZ (toward 0).
 *   - fz (FPCR.FZ): subnormal numbers count as zero.
 *   - NaN, +/-Inf, and any value whose rounded result is outside
 *     [-2^(N-1), 2^(N-1) - 1] return exact -2^(N-1).
 *   - Zero preserves sign.
 */
static uint64_t frintn_bits(uint64_t bits, int is_f64, int is_64, uint32_t rm, uint32_t fz) {
    uint32_t ebits = is_f64 ? 11u : 8u;
    uint32_t mbits = is_f64 ? 52u : 23u;
    int32_t  bias  = is_f64 ? 1023 : 127;
    int32_t  limit_exp = is_64 ? 63 : 31; /* N - 1 */

    uint64_t sign_shift = (uint64_t)(ebits + mbits);
    uint64_t sign = (bits >> sign_shift) & 1ULL;
    uint64_t emask = (1ULL << ebits) - 1ULL;
    uint64_t mmask = (1ULL << mbits) - 1ULL;
    uint32_t raw_exp = (uint32_t)((bits >> mbits) & emask);
    uint64_t frac = bits & mmask;

    /* Exact -2^(N-1) encoding in the same FP format. */
    uint64_t neg_min = (1ULL << sign_shift) | ((uint64_t)(uint32_t)(bias + limit_exp) << mbits);

    /* NaN or Inf -> -2^(N-1) */
    if (raw_exp == (uint32_t)emask) {
        return neg_min;
    }

    /* +0.0 / -0.0 -> preserve sign */
    if (raw_exp == 0u && frac == 0ULL) {
        return sign << sign_shift;
    }

    /* Subnormal: |x| < 2^(1-bias) < 0.5, nonzero */
    if (raw_exp == 0u) {
        int inc = (rm == 1u && !sign) || (rm == 2u && sign);
        if (!inc || fz != 0u) return sign << sign_shift;
        return (sign << sign_shift) | ((uint64_t)(uint32_t)bias << mbits);
    }

    int32_t exp = (int32_t)raw_exp - bias;

    /* |x| >= 2^(N-1): either exact -2^(N-1) (returns neg_min) or overflow (returns neg_min). */
    if (exp >= limit_exp) {
        return neg_min;
    }

    /* Already an exact integer and strictly within (-2^(N-1), 2^(N-1)). */
    if (exp >= (int32_t)mbits) {
        return bits;
    }

    /* 0 < |x| < 1 */
    if (exp < 0) {
        int inc = 0;
        if (rm == 0u) {
            inc = (exp == -1 && frac != 0ULL); /* ties (0.5) go to even 0 */
        } else if (rm == 1u) {
            inc = !sign;
        } else if (rm == 2u) {
            inc = (int)sign;
        }
        if (!inc) return sign << sign_shift;
        return (sign << sign_shift) | ((uint64_t)(uint32_t)bias << mbits);
    }

    /* 0 <= exp < mbits */
    uint32_t shift = mbits - (uint32_t)exp;
    uint64_t sig = (1ULL << mbits) | frac;
    uint64_t int_part = sig >> shift;
    uint64_t rem = sig & ((1ULL << shift) - 1ULL);

    if (rem != 0ULL) {
        int inc = 0;
        if (rm == 0u) {
            uint64_t half = 1ULL << (shift - 1u);
            inc = (rem > half) || (rem == half && (int_part & 1ULL));
        } else if (rm == 1u) {
            inc = !sign;
        } else if (rm == 2u) {
            inc = (int)sign;
        }
        if (inc) int_part++;
    }

    /* Rounded to +/-2^(N-1) -> -2^(N-1) either way (exact neg or pos overflow). */
    if (int_part == (1ULL << (uint32_t)limit_exp)) {
        return neg_min;
    }

    uint64_t shifted = int_part << shift;
    if (shifted == (1ULL << (mbits + 1u))) {
        exp++;
        shifted = 0ULL;
    }
    return (sign << sign_shift) | ((uint64_t)(uint32_t)(exp + bias) << mbits) | (shifted & mmask);
}

static inline uint64_t ror64(uint64_t x, unsigned n) {
    return (x >> n) | (x << (64u - n));
}

static inline uint64_t sha512_big_s0(uint64_t x) {
    return ror64(x, 28u) ^ ror64(x, 34u) ^ ror64(x, 39u);
}

static inline uint64_t sha512_big_s1(uint64_t x) {
    return ror64(x, 14u) ^ ror64(x, 18u) ^ ror64(x, 41u);
}

static inline uint64_t sha512_small_s0(uint64_t x) {
    return ror64(x, 1u) ^ ror64(x, 8u) ^ (x >> 7u);
}

static inline uint64_t sha512_small_s1(uint64_t x) {
    return ror64(x, 19u) ^ ror64(x, 61u) ^ (x >> 6u);
}

static uint32_t f16_to_f32_exact(uint16_t h) {
    uint32_t s = (uint32_t)(h >> 15) << 31;
    uint32_t e = (h >> 10) & 0x1Fu;
    uint32_t m = h & 0x3FFu;
    if (e == 0u) {
        if (m == 0u) return s;
        int exp = -14;
        while ((m & 0x400u) == 0u) { m <<= 1; exp--; }
        return s | ((uint32_t)(exp + 127) << 23) | ((m & 0x3FFu) << 13);
    }
    if (e == 0x1Fu) return s | 0x7F800000u | (m << 13);
    return s | ((e + 112u) << 23) | (m << 13);
}

static inline int f32_is_nan(uint32_t x)  { return (x & 0x7FFFFFFFu) > 0x7F800000u; }
static inline int f32_is_snan(uint32_t x) { return f32_is_nan(x) && ((x & 0x00400000u) == 0u); }
static inline int f32_is_inf(uint32_t x)  { return (x & 0x7FFFFFFFu) == 0x7F800000u; }
static inline int f32_is_zero(uint32_t x) { return (x & 0x7FFFFFFFu) == 0u; }
static inline uint32_t f32_ret_nan(uint32_t x, int dn) { return dn ? 0x7FC00000u : (x | 0x00400000u); }

static uint32_t fhm_fma_lane(uint32_t c, uint16_t ha, uint16_t hb, int is_sub, uint32_t fpcr) {
    int dn   = (int)((fpcr >> 25) & 1u);
    int fz   = (int)((fpcr >> 24) & 1u);
    int fz16 = (int)((fpcr >> 19) & 1u);
    uint32_t rm = (fpcr >> 22) & 3u;
    if (fz16) {
        if ((ha & 0x7C00u) == 0u) ha &= 0x8000u;
        if ((hb & 0x7C00u) == 0u) hb &= 0x8000u;
    }
    uint32_t a = f16_to_f32_exact(ha);
    uint32_t b = f16_to_f32_exact(hb);
    if (is_sub) a ^= 0x80000000u;
    if (fz && ((c & 0x7F800000u) == 0u)) c &= 0x80000000u;
    if (f32_is_snan(c)) return f32_ret_nan(c, dn);
    if (f32_is_snan(a)) return f32_ret_nan(a, dn);
    if (f32_is_snan(b)) return f32_ret_nan(b, dn);
    int a_inf = f32_is_inf(a), b_inf = f32_is_inf(b), c_inf = f32_is_inf(c);
    int a_zero = f32_is_zero(a), b_zero = f32_is_zero(b), c_zero = f32_is_zero(c);
    if ((a_inf && b_zero) || (b_inf && a_zero)) return 0x7FC00000u;
    if (f32_is_nan(c)) return f32_ret_nan(c, dn);
    if (f32_is_nan(a)) return f32_ret_nan(a, dn);
    if (f32_is_nan(b)) return f32_ret_nan(b, dn);
    uint32_t prod_sign = (a ^ b) & 0x80000000u, c_sign = c & 0x80000000u;
    if (a_inf || b_inf) {
        if (c_inf && (c_sign != prod_sign)) return 0x7FC00000u;
        return prod_sign | 0x7F800000u;
    }
    if (c_inf) return c;
    if (a_zero || b_zero) {
        if (c_zero) return (c_sign == prod_sign) ? c_sign : ((rm == 2u) ? 0x80000000u : 0x00000000u);
        return c;
    }
    int ea = (int)((a >> 23) & 0xFFu) - 127, eb = (int)((b >> 23) & 0xFFu) - 127;
    uint32_t ma = (1u << 10) | ((a >> 13) & 0x3FFu), mb = (1u << 10) | ((b >> 13) & 0x3FFu);
    uint32_t mp = ma * mb;
    int ep = ea + eb;
    if (mp >= (1u << 21)) { ep += 1; mp <<= 2; } else { mp <<= 3; }
    if (c_zero) return prod_sign | ((uint32_t)(ep + 127) << 23) | (mp & 0x7FFFFFu);
    int ec; uint32_t mc, c_raw_exp = (c >> 23) & 0xFFu;
    if (c_raw_exp == 0u) {
        mc = c & 0x7FFFFFu; ec = -126;
        while ((mc & 0x800000u) == 0u) { mc <<= 1; ec--; }
    } else {
        ec = (int)c_raw_exp - 127; mc = 0x800000u | (c & 0x7FFFFFu);
    }
    uint32_t big_sign, sml_sign; int big_exp, sml_exp; uint64_t big_sig, sml_sig;
    if (ec > ep || (ec == ep && mc >= mp)) {
        big_sign = c_sign; big_exp = ec; big_sig = (uint64_t)mc;
        sml_sign = prod_sign; sml_exp = ep; sml_sig = (uint64_t)mp;
    } else {
        big_sign = prod_sign; big_exp = ep; big_sig = (uint64_t)mp;
        sml_sign = c_sign; sml_exp = ec; sml_sig = (uint64_t)mc;
    }
    int diff = big_exp - sml_exp;
    big_sig <<= 32;
    if (diff == 0) sml_sig <<= 32;
    else if (diff < 32) sml_sig <<= (32 - diff);
    else if (diff < 64) {
        uint32_t rsh = (uint32_t)(diff - 32);
        uint64_t sticky = (sml_sig & ((1ULL << rsh) - 1ULL)) ? 1ULL : 0ULL;
        sml_sig = (sml_sig >> rsh) | sticky;
    } else sml_sig = 1ULL;
    uint64_t res_sig; uint32_t res_sign = big_sign; int res_exp = big_exp;
    if (big_sign == sml_sign) {
        res_sig = big_sig + sml_sig;
        if (res_sig >= (1ULL << 56)) { res_sig = (res_sig >> 1) | (res_sig & 1ULL); res_exp++; }
    } else {
        if (big_sig == sml_sig) return (rm == 2u) ? 0x80000000u : 0x00000000u;
        res_sig = big_sig - sml_sig;
        while (res_sig < (1ULL << 55)) { res_sig <<= 1; res_exp--; }
    }
    if (res_exp < -126) {
        if (fz) return res_sign;
        int sh = -126 - res_exp;
        if (sh >= 57) res_sig = 1ULL;
        else {
            uint64_t sticky = (res_sig & ((1ULL << sh) - 1ULL)) ? 1ULL : 0ULL;
            res_sig = (res_sig >> sh) | sticky;
        }
        res_exp = -126;
    }
    uint32_t sig24 = (uint32_t)(res_sig >> 32), rem32 = (uint32_t)(res_sig & 0xFFFFFFFFULL);
    int inc = 0;
    if (rem32 != 0u) {
        if (rm == 0u) inc = (rem32 > 0x80000000u) || (rem32 == 0x80000000u && (sig24 & 1u));
        else if (rm == 1u) inc = (res_sign == 0u);
        else if (rm == 2u) inc = (res_sign != 0u);
    }
    if (inc) {
        sig24++;
        if (sig24 == 0x01000000u) { sig24 >>= 1; res_exp++; }
    }
    if ((sig24 & 0x00800000u) == 0u) return fz ? res_sign : (res_sign | (sig24 & 0x7FFFFFu));
    if (res_exp > 127) {
        int to_inf = (rm == 0u) || (rm == 1u && res_sign == 0u) || (rm == 2u && res_sign != 0u);
        return res_sign | (to_inf ? 0x7F800000u : 0x7F7FFFFFu);
    }
    return res_sign | ((uint32_t)(res_exp + 127) << 23) | (sig24 & 0x7FFFFFu);
}

static inline uint16_t vec_f16_lane(uint64_t lo, uint64_t hi, int idx) {
    uint64_t v = (idx < 4) ? lo : hi;
    return (uint16_t)(v >> ((idx & 3) * 16));
}

/* JavaScriptCore asks "is this double an integer?" for every Math.floor() & co. with
 *     fcvtzs/fcvtns Rt, Dn;  frint32z/frint64z Dd, Dn;  fcmp Dn, Dd;  b.ne
 * and an exception for each makes them ~100x slower. scvtf Dd, Rt gives the same answer to the
 * comparison, NaN, -0 and values out of range included, so the JIT code gets that instead.
 * The one exception is 2^63: 64-bit is only done where the Int52 range check follows, directly
 * or after a zero check. Returns 1 to run the instruction at pc again. */
static int frint_to_scvtf(uint64_t pc, uint32_t w) {
    uint32_t c[6];
    if ((w & 0x7FFFFC00u) == 0x1E620000u) return 1; /* another core has just replaced it */
    uint32_t is_64 = (w >> 16) & 1u, sf = is_64 << 31, n = w & 0x3E0u, d = w & 31u;
    if ((w & 0xFFFEFC00u) != 0x1E684000u || copyin(pc - 4u, c, sizeof(c)) != 0) return 0;
    uint32_t cvt = (c[0] & ~31u) ^ (sf | n), t = c[0] & 31u;
    if (cvt != 0x1E780000u && cvt != 0x1E600000u) return 0;
    if (t == 31u || c[1] != w || d == n >> 5) return 0;
    if (c[2] != (0x1E602000u | (d << 16) | n) && c[2] != (0x1E602000u | (n << 11) | (d << 5))) return 0;
    if ((c[3] & 0xFF00001Eu) != 0x54000000u) return 0; /* b.eq, b.ne */
    if (is_64) {
        if (!(c[3] & 1u)) return 0; /* the range check is looked for behind b.ne only */
        uint32_t next = c[4], cb = next & 0xFF00001Fu;
        if (cb == (0xB4000000u | t)) {
            next = c[5]; /* cbz Xt: goes on for values other than 0 */
        } else if (cb == (0xB5000000u | t)) { /* cbnz Xt: they jump */
            int64_t off = (int64_t)((uint64_t)next << 40) >> 45;
            if (copyin(pc + 12u + (uint64_t)(off * 4), &next, 4u) != 0) return 0;
        }
        if ((next & ~31u) != 0xB24D03E0u) return 0; /* mov Xm, #0x8000000000000 */
    }
    return jit_patch_insn(pc, 0x1E620000u | sf | (t << 5) | d);
}

int emulate_arm64_ext_el0(void *state_ptr) {
    char *st = (char *)state_ptr;
    if (*(const uint32_t *)st != 0x15u) return 0; /* ARM_SAVED_STATE64 */
    uint32_t cpsr = *(const uint32_t *)(st + 0x110u);
    if ((cpsr & 0x0Cu) != 0u) return 0;           /* EL0 only */

    uint64_t pc = *(const uint64_t *)(st + 0x108u);
    uint32_t w = 0;
    if (copyin(pc, &w, 4u) != 0) return 0;

    uint32_t rn = (w >> 5) & 31u;
    uint32_t rd = w & 31u;
    volatile uint64_t *dst = (volatile uint64_t *)(st + 0x140u + (uint64_t)rd * 16u);
    const volatile uint64_t *srcn = (const volatile uint64_t *)(st + 0x140u + (uint64_t)rn * 16u);

    /* 0. FEAT_SHA3 (batched EOR3/BCAX) & FEAT_FHM (FMLAL/FMLSL) */
    if (((w & 0xFFE08000u) == 0xCE000000u) || ((w & 0xFFE08000u) == 0xCE200000u)) {
        uint32_t sha_insns[64];
        uint32_t max_in = (uint32_t)((0x4000u - (uint32_t)(pc & 0x3FFFu)) >> 2);
        if (max_in > 64u) max_in = 64u;
        uint32_t fetched = 1u;
        sha_insns[0] = w;
        if (max_in > 1u && copyin(pc, sha_insns, (uint64_t)max_in * 4u) == 0) fetched = max_in;
        uint64_t *xregs = (uint64_t *)(st + 0x08u);
        for (uint32_t i = 0u; i < fetched; i++) {
            uint32_t cw = sha_insns[i];
            if (((cw & 0xFFE08000u) == 0xCE000000u) || ((cw & 0xFFE08000u) == 0xCE200000u)) {
                int is_eor3 = ((cw & 0xFFE08000u) == 0xCE000000u);
                uint64_t *vd = (uint64_t *)(st + 0x140u + (uint64_t)(cw & 31u) * 16u);
                const uint64_t *vn = (const uint64_t *)(st + 0x140u + (uint64_t)((cw >> 5) & 31u) * 16u);
                const uint64_t *vm = (const uint64_t *)(st + 0x140u + (uint64_t)((cw >> 16) & 31u) * 16u);
                const uint64_t *va = (const uint64_t *)(st + 0x140u + (uint64_t)((cw >> 10) & 31u) * 16u);
                if (is_eor3) { vd[0] = vn[0] ^ vm[0] ^ va[0]; vd[1] = vn[1] ^ vm[1] ^ va[1]; }
                else         { vd[0] = vn[0] ^ (vm[0] & ~va[0]); vd[1] = vn[1] ^ (vm[1] & ~va[1]); }
                pc += 4u;
                continue;
            }
            if (((cw & 0xFFE0FC00u) == 0x6E201C00u) || ((cw & 0xFFE0FC00u) == 0x4EA01C00u) || ((cw & 0xFFE0FC00u) == 0x4E201C00u)) {
                uint64_t *vd = (uint64_t *)(st + 0x140u + (uint64_t)(cw & 31u) * 16u);
                const uint64_t *vn = (const uint64_t *)(st + 0x140u + (uint64_t)((cw >> 5) & 31u) * 16u);
                const uint64_t *vm = (const uint64_t *)(st + 0x140u + (uint64_t)((cw >> 16) & 31u) * 16u);
                if ((cw & 0xFFE0FC00u) == 0x6E201C00u)      { vd[0] = vn[0] ^ vm[0]; vd[1] = vn[1] ^ vm[1]; }
                else if ((cw & 0xFFE0FC00u) == 0x4EA01C00u) { vd[0] = vn[0] | vm[0]; vd[1] = vn[1] | vm[1]; }
                else                                        { vd[0] = vn[0] & vm[0]; vd[1] = vn[1] & vm[1]; }
                pc += 4u;
                continue;
            }
            if ((cw & 0xFFC00000u) == 0x3DC00000u) {
                uint32_t rt = cw & 31u, lrn = (cw >> 5) & 31u, uimm = (cw >> 10) & 0xFFFu;
                uint64_t base = (lrn == 31u) ? *(const uint64_t *)(st + 0x100u) : xregs[lrn];
                uint64_t tmp[2];
                if (copyin(base + (uint64_t)uimm * 16u, tmp, 16u) != 0) break;
                uint64_t *q1 = (uint64_t *)(st + 0x140u + (uint64_t)rt * 16u);
                q1[0] = tmp[0]; q1[1] = tmp[1];
                pc += 4u;
                continue;
            }
            break;
        }
        *(uint64_t *)(st + 0x108u) = pc;
        ml_sign_thread_state(st, pc, (uint64_t)cpsr, *(const uint64_t *)(st + 0xF8u),
                             *(const uint64_t *)(st + 0x88u), *(const uint64_t *)(st + 0x90u));
        return 1;
    }
    {
        int is_fhm_vec  = ((w & 0x9F60DC00u) == 0x0E20CC00u) && ((((w >> 29) ^ (w >> 13)) & 1u) == 1u);
        int is_fhm_elem = ((w & 0x9FC03400u) == 0x0F800000u) && ((((w >> 29) ^ (w >> 15)) & 1u) == 0u);
        if (is_fhm_vec || is_fhm_elem) {
            uint32_t rm_reg = is_fhm_vec ? ((w >> 16) & 31u) : ((w >> 16) & 15u);
            uint32_t fpcr_v = *(const volatile uint32_t *)(st + 0x344u);
            const volatile uint64_t *srcm = (const volatile uint64_t *)(st + 0x140u + (uint64_t)rm_reg * 16u);
            uint64_t d0 = dst[0], d1 = dst[1], n0 = srcn[0], n1 = srcn[1], m0 = srcm[0], m1 = srcm[1];
            int q = (int)((w >> 30) & 1u), is_part2 = (int)((w >> 29) & 1u);
            int is_sub = is_fhm_vec ? (int)((w >> 23) & 1u) : (int)((w >> 14) & 1u);
            int lanes = q ? 4 : 2, base = is_part2 ? lanes : 0;
            int eidx = (int)((((w >> 11) & 1u) << 2) | (((w >> 21) & 1u) << 1) | ((w >> 20) & 1u));
            uint64_t out0 = 0ULL, out1 = 0ULL;
            for (int i = 0; i < lanes; i++) {
                uint32_t c_lane = (uint32_t)((i < 2 ? d0 : d1) >> ((i & 1) * 32));
                uint16_t ha = vec_f16_lane(n0, n1, base + i);
                uint16_t hb = vec_f16_lane(m0, m1, is_fhm_vec ? (base + i) : eidx);
                uint32_t r = fhm_fma_lane(c_lane, ha, hb, is_sub, fpcr_v);
                if (i < 2) out0 |= ((uint64_t)r << ((i & 1) * 32));
                else       out1 |= ((uint64_t)r << ((i & 1) * 32));
            }
            dst[0] = out0; dst[1] = out1;
            goto advance_pc;
        }
    }

    if (frint_to_scvtf(pc, w)) return 1;

    /* 1. FEAT_SHA512: SHA512H, SHA512H2, SHA512SU0, SHA512SU1 */
    if ((w & 0xFFFFFC00u) == 0xCEC08000u) {
        /* SHA512SU0 Vd.2D, Vn.2D */
        uint64_t d0 = dst[0], d1 = dst[1];
        uint64_t n0 = srcn[0];
        dst[0] = d0 + sha512_small_s0(d1);
        dst[1] = d1 + sha512_small_s0(n0);
        goto advance_pc;
    }
    if ((w & 0xFFE0F000u) == 0xCE608000u) {
        uint32_t op = (w >> 10) & 3u;
        if (op <= 2u) {
            uint32_t rm = (w >> 16) & 31u;
            const volatile uint64_t *srcm = (const volatile uint64_t *)(st + 0x140u + (uint64_t)rm * 16u);
            uint64_t d0 = dst[0], d1 = dst[1];
            uint64_t n0 = srcn[0], n1 = srcn[1];
            uint64_t m0 = srcm[0], m1 = srcm[1];
            if (op == 0u) {
                /* SHA512H Qd, Qn, Vm.2D */
                uint64_t out1 = sha512_big_s1(m1) + ((m1 & n0) ^ (~m1 & n1)) + d1;
                uint64_t t = out1 + m0;
                uint64_t out0 = sha512_big_s1(t) + ((t & m1) ^ (~t & n0)) + d0;
                dst[0] = out0;
                dst[1] = out1;
            } else if (op == 1u) {
                /* SHA512H2 Qd, Qn, Vm.2D */
                uint64_t out1 = sha512_big_s0(m0) + ((m0 & n0) ^ (m0 & m1) ^ (n0 & m1)) + d1;
                uint64_t out0 = sha512_big_s0(out1) + ((out1 & m0) ^ (out1 & m1) ^ (m0 & m1)) + d0;
                dst[0] = out0;
                dst[1] = out1;
            } else {
                /* SHA512SU1 Vd.2D, Vn.2D, Vm.2D */
                dst[0] = d0 + m0 + sha512_small_s1(n0);
                dst[1] = d1 + m1 + sha512_small_s1(n1);
            }
            goto advance_pc;
        }
    }

    /* 2. FEAT_FRINTTS: FRINT32Z/X, FRINT64Z/X (scalar & AdvSIMD) */
    int is_scalar = ((w & 0xFFBE7C00u) == 0x1E284000u);
    int is_vec    = ((w & 0x9FBFEC00u) == 0x0E21E800u);
    if (!is_scalar && !is_vec) return 0;

    uint32_t fpcr = *(const volatile uint32_t *)(st + 0x344u);
    uint32_t fpcr_rm = (fpcr >> 22) & 3u;
    uint32_t fz = (fpcr >> 24) & 1u;

    uint64_t s0 = srcn[0], s1 = srcn[1];
    uint64_t d0 = 0ULL, d1 = 0ULL;

    if (is_scalar) {
        int is_f64 = (int)((w >> 22) & 1u);
        int is_exact = (int)((w >> 15) & 1u);
        int is_64 = (int)((w >> 16) & 1u);
        uint32_t rm = is_exact ? fpcr_rm : 3u;
        uint64_t in = is_f64 ? s0 : (s0 & 0xFFFFFFFFULL);
        d0 = frintn_bits(in, is_f64, is_64, rm, fz);
    } else {
        int q = (int)((w >> 30) & 1u);
        int is_exact = (int)((w >> 29) & 1u);
        int is_f64 = (int)((w >> 22) & 1u);
        int is_64 = (int)((w >> 12) & 1u);
        if (is_f64 && !q) return 0; /* 1D reserved */
        uint32_t rm = is_exact ? fpcr_rm : 3u;
        if (is_f64) {
            d0 = frintn_bits(s0, 1, is_64, rm, fz);
            d1 = frintn_bits(s1, 1, is_64, rm, fz);
        } else {
            uint64_t l0 = frintn_bits(s0 & 0xFFFFFFFFULL, 0, is_64, rm, fz);
            uint64_t l1 = frintn_bits(s0 >> 32,           0, is_64, rm, fz);
            d0 = l0 | (l1 << 32);
            if (q) {
                uint64_t l2 = frintn_bits(s1 & 0xFFFFFFFFULL, 0, is_64, rm, fz);
                uint64_t l3 = frintn_bits(s1 >> 32,           0, is_64, rm, fz);
                d1 = l2 | (l3 << 32);
            }
        }
    }

    dst[0] = d0;
    dst[1] = d1;

advance_pc:
    {
        uint64_t new_pc = pc + 4u;
        *(uint64_t *)(st + 0x108u) = new_pc;
        uint64_t lr  = *(const uint64_t *)(st + 0xF8u);
        uint64_t x16 = *(const uint64_t *)(st + 0x88u);
        uint64_t x17 = *(const uint64_t *)(st + 0x90u);
        ml_sign_thread_state(st, new_pc, (uint64_t)cpsr, lr, x16, x17);
    }
    return 1;
}

__attribute__((naked)) void arm64_emu_ext_trampoline(void) {
    __asm__ volatile(
        "stp  x29, x30, [sp, #-32]!\n"
        "str  x0, [sp, #16]\n"
        "bl   emulate_arm64_ext_el0\n"
        "cbnz w0, 1f\n"
        "ldr  x0, [sp, #16]\n"
        "ldp  x29, x30, [sp], #32\n"
        "b    sleh_undef_prev_trampoline\n"
        "1:\n"
        "ldp  x29, x30, [sp], #32\n"
        "b    sleh_sync_clean_exit\n"
    );
}
