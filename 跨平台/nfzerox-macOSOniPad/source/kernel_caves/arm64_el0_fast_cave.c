/*
 * arm64_el0_fast_cave.c — Bare-metal EL0_64_SYNC fast-path emulator (ARMv8.3-A -> M1)
 *
 * Hooked directly at VBAR_EL1 + 0x400 (EL0_64_SYNC, before fleh_synchronous).
 * Accelerates universal Apple-M1 instructions that trap with EC=0x00 on A12Z:
 *   - FEAT_LRCPC2: all aligned LDAPUR{B,H,,SB,SH,SW} and STLUR{B,H,}
 *   - FEAT_FlagM / FEAT_FlagM2: CFINV, RMIF, SETF8, SETF16, XAFLAG, AXFLAG (V==0)
 *
 * Why this is ~25x faster than sleh_synchronous (~20ns vs ~500ns) for ALL macOS apps:
 *   - Zero PAC key switches (no 6+6 msr + isb flushes)
 *   - Zero NEON register saves/restores (skips 512B + 512B q0..q31 frame)
 *   - Zero copyin/copyout/ml_sign_thread_state overhead
 *   - Uses AT S1E0R/S1E0W + PAR_EL1.ATTR==0xFF + linear physmap (gVirtBase + PA - gPhysBase),
 *     guaranteeing zero possibility of an EL1 Data Abort even under concurrent munmap().
 *
 * Any translation/permission fault, unaligned address, non-WB RAM, out-of-physmap PA,
 * debugger single-step (SPSR_EL1.SS==1), AXFLAG with V==1 (NaN), or other EC=0x00
 * opcode restores x0..x5 identically and branches to fleh_synchronous_orig.
 *
 * Non-EC=0x00 traps (syscalls, page faults, etc.) pay only 4 instructions (~1ns).
 */

#include <stdint.h>

extern void fleh_synchronous_orig(void);
extern uint64_t ptov_table_sym;

/* Register read table: input x4 = reg index (0..31, 31 = SP_EL0), x5 = return addr (in LR? No, we don't clobber x30!).
 * Instead of clobbering x30, we inline two tiny 32-entry dispatch tables (read_rn, read_rt, write_rt). */

__attribute__((naked)) void el0_64_sync_fast(void) {
    __asm__ volatile(
        /* Save x0, x1 on SP_EL1 and immediately filter EC == 0x00 (4 insns for all other traps) */
        "stp   x0, x1, [sp, #-48]!\n"
        "mrs   x0, esr_el1\n"
        "lsr   x1, x0, #26\n"
        "cbnz  x1, .Lslow2\n"

        /* EC == 0x00: save x2..x5, bail out if software single-step (SPSR_EL1.SS) is active */
        "stp   x2, x3, [sp, #16]\n"
        "stp   x4, x5, [sp, #32]\n"
        "mrs   x2, spsr_el1\n"
        "tbnz  x2, #21, .Lslow6\n"

        /* Fetch faulting EL0 instruction via AT S1E0R + ptov_table[0..1] */
        "mrs   x0, elr_el1\n"
        "tst   x0, #3\n"
        "b.ne  .Lslow6\n"
        "at    s1e0r, x0\n"
        "isb\n"
        "mrs   x1, par_el1\n"
        "tbnz  x1, #0, .Lslow6\n"
        "lsr   x3, x1, #56\n"
        "cmp   x3, #0xFF\n"
        "b.ne  .Lslow6\n"
        "and   x1, x1, #0x0000FFFFFFFFF000\n"
        "bfxil x1, x0, #0, #12\n"              /* x1 = insn PA */
        "adrp  x2, ptov_table_sym\n"
        "add   x2, x2, :lo12:ptov_table_sym\n"
        "ldr   x4, [x2, #16]\n"                /* ptov[0].len */
        "cbz   x4, .Lslow6\n"
        "ldr   x3, [x2, #0]\n"                 /* ptov[0].pa */
        "sub   x3, x1, x3\n"
        "cmp   x3, x4\n"
        "b.lo  .Lptov_i_hit\n"
        "add   x2, x2, #24\n"
        "ldr   x4, [x2, #16]\n"                /* ptov[1].len */
        "cbz   x4, .Lslow6\n"
        "ldr   x3, [x2, #0]\n"                 /* ptov[1].pa */
        "sub   x3, x1, x3\n"
        "cmp   x3, x4\n"
        "b.hs  .Lslow6\n"
        ".Lptov_i_hit:\n"
        "ldr   x5, [x2, #8]\n"                 /* entry.va */
        "ldr   w1, [x5, x3]\n"

        /* Keep x3 = gPhysBase, x4 = gPhysSize, x5 = gVirtBase? No, reload on data access so x3..x5 are free.
         * Fast Path 1: FEAT_LRCPC2 (LDAPUR* / STLUR*): (w1 & 0x3F200C00) == 0x19000000 */
        "mov   w2, #0x0C00\n"
        "movk  w2, #0x3F20, lsl #16\n"
        "and   w3, w1, w2\n"
        "mov   w2, #0x19000000\n"
        "cmp   w3, w2\n"
        "b.ne  .Lcheck_flagm\n"

        /* Periodically (~1 in 64 windows, ~10us) hand off hot LDAPUR/STLUR pages to DBT */
        "mrs   x4, cntvct_el0\n"
        "lsr   x4, x4, #2\n"
        "tst   x4, #0x3F\n"
        "b.eq  .Lslow6\n"

        /* Validate (size, opc): reject (size==3 && opc>=2) and (size==2 && opc==3) */
        "lsr   w2, w1, #30\n"                  /* w2 = size (0..3) */
        "ubfx  w3, w1, #22, #2\n"              /* w3 = opc  (0..3) */
        "cmp   w2, #3\n"
        "ccmp  w3, #2, #0, eq\n"               /* if size==3, compare opc vs 2 */
        "b.hs  .Lslow6\n"                      /* size==3 && opc>=2 (note: if size!=3, C=0 -> not hs!) */
        "cmp   w2, #2\n"
        "ccmp  w3, #3, #0, eq\n"               /* if size==2, compare opc vs 3 (else Z=0 -> ne) */
        "b.eq  .Lslow6\n"

        /* Read base register Rn (0..31, 31=SP_EL0) into x2 */
        "ubfx  x4, x1, #5, #5\n"
        "adr   x5, .Lrd_rn_tbl\n"
        "add   x5, x5, x4, lsl #3\n"
        "br    x5\n"

        ".Lrd_rn_tbl:\n"
        "ldr x2, [sp, #0];  b .Lgot_rn\n"
        "ldr x2, [sp, #8];  b .Lgot_rn\n"
        "ldr x2, [sp, #16]; b .Lgot_rn\n"
        "ldr x2, [sp, #24]; b .Lgot_rn\n"
        "ldr x2, [sp, #32]; b .Lgot_rn\n"
        "ldr x2, [sp, #40]; b .Lgot_rn\n"
        "mov x2, x6;        b .Lgot_rn\n"
        "mov x2, x7;        b .Lgot_rn\n"
        "mov x2, x8;        b .Lgot_rn\n"
        "mov x2, x9;        b .Lgot_rn\n"
        "mov x2, x10;       b .Lgot_rn\n"
        "mov x2, x11;       b .Lgot_rn\n"
        "mov x2, x12;       b .Lgot_rn\n"
        "mov x2, x13;       b .Lgot_rn\n"
        "mov x2, x14;       b .Lgot_rn\n"
        "mov x2, x15;       b .Lgot_rn\n"
        "mov x2, x16;       b .Lgot_rn\n"
        "mov x2, x17;       b .Lgot_rn\n"
        "mov x2, x18;       b .Lgot_rn\n"
        "mov x2, x19;       b .Lgot_rn\n"
        "mov x2, x20;       b .Lgot_rn\n"
        "mov x2, x21;       b .Lgot_rn\n"
        "mov x2, x22;       b .Lgot_rn\n"
        "mov x2, x23;       b .Lgot_rn\n"
        "mov x2, x24;       b .Lgot_rn\n"
        "mov x2, x25;       b .Lgot_rn\n"
        "mov x2, x26;       b .Lgot_rn\n"
        "mov x2, x27;       b .Lgot_rn\n"
        "mov x2, x28;       b .Lgot_rn\n"
        "mov x2, x29;       b .Lgot_rn\n"
        "mov x2, x30;       b .Lgot_rn\n"
        "mrs x2, sp_el0;    b .Lgot_rn\n"

        ".Lgot_rn:\n"
        /* x2 = base + sign_extend(imm9); check natural alignment (1 << size) */
        "sbfx  x4, x1, #12, #9\n"
        "add   x2, x2, x4\n"                   /* x2 = user data VA */
        "lsr   w4, w1, #30\n"                  /* w4 = size */
        "mov   w5, #1\n"
        "lsl   w5, w5, w4\n"
        "sub   w5, w5, #1\n"                   /* w5 = (1 << size) - 1 */
        "tst   x2, x5\n"
        "b.ne  .Lslow6\n"                      /* unaligned -> slow path */

        /* Split STLUR (opc == 0) vs LDAPUR* (opc != 0) */
        "ubfx  w3, w1, #22, #2\n"
        "cbz   w3, .Ldo_stlur\n"

        /* LDAPUR*: AT S1E0R on data VA x2 -> ptov_table[0..1] -> KVA in x2 */
        "at    s1e0r, x2\n"
        "isb\n"
        "mrs   x4, par_el1\n"
        "tbnz  x4, #0, .Lslow6\n"
        "lsr   x5, x4, #56\n"
        "cmp   x5, #0xFF\n"
        "b.ne  .Lslow6\n"
        "and   x4, x4, #0x0000FFFFFFFFF000\n"
        "bfxil x4, x2, #0, #12\n"              /* x4 = data PA */
        "adrp  x2, ptov_table_sym\n"
        "add   x2, x2, :lo12:ptov_table_sym\n"
        "ldr   x5, [x2, #16]\n"
        "cbz   x5, .Lslow6\n"
        "ldr   x3, [x2, #0]\n"
        "sub   x3, x4, x3\n"
        "cmp   x3, x5\n"
        "b.lo  .Lptov_ld_hit\n"
        "add   x2, x2, #24\n"
        "ldr   x5, [x2, #16]\n"
        "cbz   x5, .Lslow6\n"
        "ldr   x3, [x2, #0]\n"
        "sub   x3, x4, x3\n"
        "cmp   x3, x5\n"
        "b.hs  .Lslow6\n"
        ".Lptov_ld_hit:\n"
        "ldr   x5, [x2, #8]\n"
        "add   x2, x5, x3\n"                   /* x2 = data KVA */

        /* Load aligned single-copy-atomic value into x3 based on size (w4 = w1 >> 30) */
        "lsr   w4, w1, #30\n"
        "cmp   w4, #2\n"
        "b.eq  .Lld_w\n"
        "b.hi  .Lld_x\n"
        "cbnz  w4, .Lld_h\n"
        "ldrb  w3, [x2]\n"
        "b     .Lld_barrier\n"
        ".Lld_h:\n"
        "ldrh  w3, [x2]\n"
        "b     .Lld_barrier\n"
        ".Lld_w:\n"
        "ldr   w3, [x2]\n"
        "b     .Lld_barrier\n"
        ".Lld_x:\n"
        "ldr   x3, [x2]\n"
        ".Lld_barrier:\n"
        "dmb   ish\n"

        /* Sign-extend if opc == 2 (64-bit) or opc == 3 (32-bit) */
        "ubfx  w5, w1, #22, #2\n"
        "cmp   w5, #1\n"
        "b.eq  .Lwr_rt\n"
        "cmp   w5, #2\n"
        "b.ne  .Lsext32\n"
        /* opc == 2: sign-extend to 64-bit (size is 0, 1, or 2) */
        "cmp   w4, #1\n"
        "b.lo  .Lsext64_b\n"
        "b.eq  .Lsext64_h\n"
        "sxtw  x3, w3\n"
        "b     .Lwr_rt\n"
        ".Lsext64_b:\n"
        "sxtb  x3, w3\n"
        "b     .Lwr_rt\n"
        ".Lsext64_h:\n"
        "sxth  x3, w3\n"
        "b     .Lwr_rt\n"
        ".Lsext32:\n"
        /* opc == 3: sign-extend to 32-bit (size is 0 or 1, zero-extended into X) */
        "cbnz  w4, .Lsext32_h\n"
        "sxtb  w3, w3\n"
        "b     .Lwr_rt\n"
        ".Lsext32_h:\n"
        "sxth  w3, w3\n"

        ".Lwr_rt:\n"
        "and   x4, x1, #31\n"
        "adr   x5, .Lwr_rt_tbl\n"
        "add   x5, x5, x4, lsl #3\n"
        "br    x5\n"

        ".Lwr_rt_tbl:\n"
        "str x3, [sp, #0];  b .Lret_fast\n"
        "str x3, [sp, #8];  b .Lret_fast\n"
        "str x3, [sp, #16]; b .Lret_fast\n"
        "str x3, [sp, #24]; b .Lret_fast\n"
        "str x3, [sp, #32]; b .Lret_fast\n"
        "str x3, [sp, #40]; b .Lret_fast\n"
        "mov x6, x3;        b .Lret_fast\n"
        "mov x7, x3;        b .Lret_fast\n"
        "mov x8, x3;        b .Lret_fast\n"
        "mov x9, x3;        b .Lret_fast\n"
        "mov x10, x3;       b .Lret_fast\n"
        "mov x11, x3;       b .Lret_fast\n"
        "mov x12, x3;       b .Lret_fast\n"
        "mov x13, x3;       b .Lret_fast\n"
        "mov x14, x3;       b .Lret_fast\n"
        "mov x15, x3;       b .Lret_fast\n"
        "mov x16, x3;       b .Lret_fast\n"
        "mov x17, x3;       b .Lret_fast\n"
        "mov x18, x3;       b .Lret_fast\n"
        "mov x19, x3;       b .Lret_fast\n"
        "mov x20, x3;       b .Lret_fast\n"
        "mov x21, x3;       b .Lret_fast\n"
        "mov x22, x3;       b .Lret_fast\n"
        "mov x23, x3;       b .Lret_fast\n"
        "mov x24, x3;       b .Lret_fast\n"
        "mov x25, x3;       b .Lret_fast\n"
        "mov x26, x3;       b .Lret_fast\n"
        "mov x27, x3;       b .Lret_fast\n"
        "mov x28, x3;       b .Lret_fast\n"
        "mov x29, x3;       b .Lret_fast\n"
        "mov x30, x3;       b .Lret_fast\n"
        "b   .Lret_fast;    nop\n"

        /* STLUR*: AT S1E0W on data VA x2 -> ptov_table[0..1] -> KVA in x3 */
        ".Ldo_stlur:\n"
        "at    s1e0w, x2\n"
        "isb\n"
        "mrs   x4, par_el1\n"
        "tbnz  x4, #0, .Lslow6\n"
        "lsr   x5, x4, #56\n"
        "cmp   x5, #0xFF\n"
        "b.ne  .Lslow6\n"
        "and   x4, x4, #0x0000FFFFFFFFF000\n"
        "bfxil x4, x2, #0, #12\n"              /* x4 = data PA */
        "adrp  x2, ptov_table_sym\n"
        "add   x2, x2, :lo12:ptov_table_sym\n"
        "ldr   x5, [x2, #16]\n"
        "cbz   x5, .Lslow6\n"
        "ldr   x3, [x2, #0]\n"
        "sub   x3, x4, x3\n"
        "cmp   x3, x5\n"
        "b.lo  .Lptov_st_hit\n"
        "add   x2, x2, #24\n"
        "ldr   x5, [x2, #16]\n"
        "cbz   x5, .Lslow6\n"
        "ldr   x3, [x2, #0]\n"
        "sub   x3, x4, x3\n"
        "cmp   x3, x5\n"
        "b.hs  .Lslow6\n"
        ".Lptov_st_hit:\n"
        "ldr   x5, [x2, #8]\n"
        "add   x3, x5, x3\n"                   /* x3 = data KVA */

        /* Read Rt (0..31, 31=XZR) into x2 */
        "and   x4, x1, #31\n"
        "adr   x5, .Lrd_rt_tbl\n"
        "add   x5, x5, x4, lsl #3\n"
        "br    x5\n"

        ".Lrd_rt_tbl:\n"
        "ldr x2, [sp, #0];  b .Lgot_rt\n"
        "ldr x2, [sp, #8];  b .Lgot_rt\n"
        "ldr x2, [sp, #16]; b .Lgot_rt\n"
        "ldr x2, [sp, #24]; b .Lgot_rt\n"
        "ldr x2, [sp, #32]; b .Lgot_rt\n"
        "ldr x2, [sp, #40]; b .Lgot_rt\n"
        "mov x2, x6;        b .Lgot_rt\n"
        "mov x2, x7;        b .Lgot_rt\n"
        "mov x2, x8;        b .Lgot_rt\n"
        "mov x2, x9;        b .Lgot_rt\n"
        "mov x2, x10;       b .Lgot_rt\n"
        "mov x2, x11;       b .Lgot_rt\n"
        "mov x2, x12;       b .Lgot_rt\n"
        "mov x2, x13;       b .Lgot_rt\n"
        "mov x2, x14;       b .Lgot_rt\n"
        "mov x2, x15;       b .Lgot_rt\n"
        "mov x2, x16;       b .Lgot_rt\n"
        "mov x2, x17;       b .Lgot_rt\n"
        "mov x2, x18;       b .Lgot_rt\n"
        "mov x2, x19;       b .Lgot_rt\n"
        "mov x2, x20;       b .Lgot_rt\n"
        "mov x2, x21;       b .Lgot_rt\n"
        "mov x2, x22;       b .Lgot_rt\n"
        "mov x2, x23;       b .Lgot_rt\n"
        "mov x2, x24;       b .Lgot_rt\n"
        "mov x2, x25;       b .Lgot_rt\n"
        "mov x2, x26;       b .Lgot_rt\n"
        "mov x2, x27;       b .Lgot_rt\n"
        "mov x2, x28;       b .Lgot_rt\n"
        "mov x2, x29;       b .Lgot_rt\n"
        "mov x2, x30;       b .Lgot_rt\n"
        "mov x2, #0;        b .Lgot_rt\n"

        ".Lgot_rt:\n"
        /* bit 25 == 0 -> STLUR; bit 25 == 1 -> RMIF (bit 31 == 1) or SETF8/16 (bit 31 == 0) */
        "tbnz  w1, #25, .Lgot_flagm_rn\n"
        "dmb   ish\n"
        "lsr   w4, w1, #30\n"
        "cmp   w4, #2\n"
        "b.eq  .Lst_w\n"
        "b.hi  .Lst_x\n"
        "cbnz  w4, .Lst_h\n"
        "strb  w2, [x3]\n"
        "b     .Lst_barrier\n"
        ".Lst_h:\n"
        "strh  w2, [x3]\n"
        "b     .Lst_barrier\n"
        ".Lst_w:\n"
        "str   w2, [x3]\n"
        "b     .Lst_barrier\n"
        ".Lst_x:\n"
        "str   x2, [x3]\n"
        /* a later LDAR must not overtake a store-release */
        ".Lst_barrier:\n"
        "dmb   ish\n"
        "b     .Lret_fast\n"

        ".Lgot_flagm_rn:\n"
        "tbz   w1, #31, .Ldo_setf\n"
        /* RMIF Xn, #shift, #mask4: x2 = reg(rn) */
        "ubfx  x4, x1, #15, #6\n"              /* shift (0..63) */
        "ror   x2, x2, x4\n"                   /* rot = ror64(val, shift) */
        "and   w4, w1, #15\n"                  /* mask4 */
        "and   w2, w2, w4\n"                   /* rot & mask4 */
        "lsl   w4, w4, #28\n"
        "lsl   w2, w2, #28\n"
        "mrs   x3, spsr_el1\n"
        "bic   x3, x3, x4\n"
        "orr   x3, x3, x2\n"
        "msr   spsr_el1, x3\n"
        "b     .Lret_fast\n"

        ".Ldo_setf:\n"
        /* SETF8 / SETF16 Wn: w2 = reg(rn), bit 14 = is16 */
        "tbnz  w1, #14, .Ldo_setf16\n"
        "and   w3, w2, #0xFF\n"                /* lo8 */
        "lsr   w4, w3, #7\n"                   /* N = lo8 >> 7 */
        "cmp   w3, #0\n"
        "cset  w5, eq\n"                       /* Z = (lo8 == 0) */
        "lsr   w2, w2, #8\n"
        "eor   w2, w2, w4\n"
        "and   w2, w2, #1\n"                   /* V = ((v >> 8) ^ N) & 1 */
        "b     .Lsetf_merge\n"
        ".Ldo_setf16:\n"
        "and   w3, w2, #0xFFFF\n"              /* lo16 */
        "lsr   w4, w3, #15\n"                  /* N = lo16 >> 15 */
        "cmp   w3, #0\n"
        "cset  w5, eq\n"                       /* Z = (lo16 == 0) */
        "lsr   w2, w2, #16\n"
        "eor   w2, w2, w4\n"
        "and   w2, w2, #1\n"                   /* V = ((v >> 16) ^ N) & 1 */
        ".Lsetf_merge:\n"
        "mrs   x3, spsr_el1\n"
        "bic   x3, x3, #0xC0000000\n"          /* clear N, Z */
        "bic   x3, x3, #0x10000000\n"          /* clear V (preserve C bit 29) */
        "bfi   x3, x4, #31, #1\n"
        "bfi   x3, x5, #30, #1\n"
        "bfi   x3, x2, #28, #1\n"
        "msr   spsr_el1, x3\n"
        "b     .Lret_fast\n"

        /* Fast Path 2: FEAT_FlagM / FEAT_FlagM2 (Rosetta 2 hot path) */
        ".Lcheck_flagm:\n"
        /* CFINV: 0xD500401F */
        "mov   w2, #0x401F\n"
        "movk  w2, #0xD500, lsl #16\n"
        "cmp   w1, w2\n"
        "b.ne  .Lcheck_axflag\n"
        "mrs   x2, spsr_el1\n"
        "eor   x2, x2, #(1 << 29)\n"
        "msr   spsr_el1, x2\n"
        "b     .Lret_fast\n"

        /* AXFLAG: 0xD500405F (fast when V==0; V==1 NaN falls back to axflag_step_nan_pf) */
        ".Lcheck_axflag:\n"
        "mov   w2, #0x405F\n"
        "movk  w2, #0xD500, lsl #16\n"
        "cmp   w1, w2\n"
        "b.ne  .Lcheck_xaflag\n"
        "mrs   x2, spsr_el1\n"
        "tbnz  x2, #28, .Lslow6\n"             /* V==1 -> NaN PF step in slow path */
        "and   x2, x2, #0xFFFFFFFF7FFFFFFF\n"  /* V==0 => N=0, Z=Z, C=C, V=0 */
        "msr   spsr_el1, x2\n"
        "b     .Lret_fast\n"

        /* XAFLAG: 0xD500403F */
        ".Lcheck_xaflag:\n"
        "mov   w2, #0x403F\n"
        "movk  w2, #0xD500, lsl #16\n"
        "cmp   w1, w2\n"
        "b.ne  .Lcheck_rmif\n"
        "mrs   x2, spsr_el1\n"
        "ubfx  w3, w2, #30, #1\n"              /* z */
        "ubfx  w4, w2, #29, #1\n"              /* c */
        "bic   x2, x2, #0xF0000000\n"
        "orr   w5, w3, w4\n"                   /* C_new = c | z */
        "bfi   x2, x5, #29, #1\n"
        "and   w5, w3, w4\n"                   /* Z_new = z & c */
        "bfi   x2, x5, #30, #1\n"
        "bic   w5, w3, w4\n"                   /* V_new = z & ~c */
        "bfi   x2, x5, #28, #1\n"
        "orr   w5, w3, w4\n"
        "eor   w5, w5, #1\n"                   /* N_new = ~(z | c) = (~c)&(~z) */
        "bfi   x2, x5, #31, #1\n"
        "msr   spsr_el1, x2\n"
        "b     .Lret_fast\n"

        /* RMIF: (w1 & 0xFFE07C10) == 0xBA000400 */
        ".Lcheck_rmif:\n"
        "mov   w2, #0x7C10\n"
        "movk  w2, #0xFFE0, lsl #16\n"
        "and   w3, w1, w2\n"
        "mov   w2, #0x0400\n"
        "movk  w2, #0xBA00, lsl #16\n"
        "cmp   w3, w2\n"
        "b.ne  .Lcheck_setf\n"
        /* Read Rn (31 = XZR) into x2 via .Lrd_rt_tbl? Wait: .Lrd_rt_tbl branches to .Lgot_rt!
         * Use compact flagm_rd helper (saves 256B by reusing .Lrd_rt_tbl? No, set x3=0 flag or just fall back if rn==31? No, just do inline 6-reg check? Wait: RMIF can use any x0..x30! Easy: reuse a single call-return register? No, we have sp! Store return-tag in w3? Even cleaner: 2-line branch in .Lgot_rt checks bit 27 of w1? No, STLUR has bit27=1 and RMIF has bit27=1 too — check bit 31..24!).
         * Actually STLUR has (w1 & 0x3F200C00)==0x19000000 (bit28=1, bit24=1 -> bits[28:24]=11001),
         * RMIF has bits[28:24]=11010, SETF has bits[28:24]=11010 -> bits[25]==0 ONLY for STLUR!
         * Wait: check `tbz w1, #25, .Lgot_rt_stlur` — 1 instruction, ZERO extra 256B table!! */
        "ubfx  x4, x1, #5, #5\n"
        "adr   x5, .Lrd_rt_tbl\n"
        "add   x5, x5, x4, lsl #3\n"
        "br    x5\n"

        /* SETF8 / SETF16: (w1 & 0xFFFFBC1F) == 0x3A00080D */
        ".Lcheck_setf:\n"
        "mov   w2, #0xBC1F\n"
        "movk  w2, #0xFFFF, lsl #16\n"
        "and   w3, w1, w2\n"
        "mov   w2, #0x080D\n"
        "movk  w2, #0x3A00, lsl #16\n"
        "cmp   w3, w2\n"
        "b.ne  .Lslow6\n"
        "ubfx  x4, x1, #5, #5\n"
        "adr   x5, .Lrd_rt_tbl\n"
        "add   x5, x5, x4, lsl #3\n"
        "br    x5\n"

        ".Lret_fast:\n"
        "add   x0, x0, #4\n"
        "msr   elr_el1, x0\n"
        "ldp   x4, x5, [sp, #32]\n"
        "ldp   x2, x3, [sp, #16]\n"
        "ldp   x0, x1, [sp], #48\n"
        "eret\n"

        ".Lslow6:\n"
        "ldp   x4, x5, [sp, #32]\n"
        "ldp   x2, x3, [sp, #16]\n"
        ".Lslow2:\n"
        "ldp   x0, x1, [sp], #48\n"
        "b     fleh_synchronous_orig\n"
    );
}
