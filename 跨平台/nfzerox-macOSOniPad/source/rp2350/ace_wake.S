/*
 * ace_wake.S: keep the USB-C controller (ACE, a CD3217) alive when SecureROM
 * starts a second time.
 *
 * On the 2018 iPads the ACE hangs while the restarted ROM brings up USB again;
 * it then answers nobody, so there is no charging until the iPad is force
 * restarted.  It survives if it is awake at that moment, and any I2C traffic
 * wakes it (found by atiftorlakovic, burnegg/usbliter8-t8027#3).  To wake it
 * before the restart is too early: it answers, but hangs later all the same.
 *
 * So address it a few times by hand on the two pins of its I2C bus.  Each round
 * is the first half of a register read: START, address 0x38 (write), register
 * number 0x03 (mode), STOP.  No register is written.  The lines are only pulled
 * low or released, never driven high, and both pins get their settings back.
 * A bus that is not idle is left alone, and if the clock is held down too long
 * the whole thing is given up, so stray bits never end up as register data and
 * the ROM is not held up either.
 *
 * Returns two ASCII digits, low byte first: how many of the 8 rounds answered
 * to the address, and how many to the register number.
 *
 * Uses neither the stack nor any data, x0-x17 only.
 */

#define ACE_PINS        0x23C100330     // GPIO 204 = SDA, the next one (205) = SCL
#define ACE_ADDR_W      0x70            // 0x38, write
#define ACE_REG_MODE    0x03
#define ACE_ROUNDS      8

// CNTPCT_EL0 runs at 24 MHz
#define T_HALF          120             // 5 us
#define T_GAP           0x10000         // 2.7 ms, so a round starts every 3 ms
#define T_STRETCH       0x80000         // 22 ms, how long the ACE may hold SCL at once
#define T_TOTAL         0x200000        // 87 ms, limit for everything (normally 25 ms)

#define PIN_MASK        0x7026F         // level, mode, function, input enable, group
#define PIN_RELEASE     0x70200         // GPIO, input
#define PIN_LOW         0x2             // + output (the level bit stays 0)

#define rPINS   x9
#define rSDA    w10                     // value that releases SDA
#define rSCL    w11                     // value that releases SCL
#define rSDA0   w12                     // settings found
#define rSCL0   w13

// Goes into the ROM copy behind the trampoline
.section __TEXT, __tramp

.balign 4
.globl _ace_wake
_ace_wake:
    mov     x17, x30

    mov     x0, #T_GAP                  // let a transfer of the ROM finish
    bl      ace_delay

    movz    rPINS, #(ACE_PINS & 0xFFFF)
    movk    rPINS, #((ACE_PINS >> 16) & 0xFFFF), lsl #16
    movk    rPINS, #(ACE_PINS >> 32), lsl #32
    ldr     rSDA0, [rPINS]
    ldr     rSCL0, [rPINS, #4]

    movz    w0, #(PIN_MASK & 0xFFFF)
    movk    w0, #(PIN_MASK >> 16), lsl #16
    movz    w1, #(PIN_RELEASE & 0xFFFF)
    movk    w1, #(PIN_RELEASE >> 16), lsl #16
    bic     rSDA, rSDA0, w0
    orr     rSDA, rSDA, w1
    bic     rSCL, rSCL0, w0
    orr     rSCL, rSCL, w1

    movz    w6, #0x3030                 // "00"
    mov     w7, #ACE_ROUNDS
    mrs     x14, CNTPCT_EL0

1:  str     rSDA, [rPINS]
    bl      ace_scl_high
    ldr     w0, [rPINS]
    tbz     w0, #0, 3f                  // SDA is held down: not idle

    orr     w1, rSDA, #PIN_LOW          // START
    str     w1, [rPINS]
    bl      ace_delay_half
    bl      ace_scl_low

    mov     w3, #((ACE_ADDR_W << 1) | 1)
    bl      ace_byte
    tbnz    w0, #0, 2f
    add     w6, w6, #0x001

    mov     w3, #((ACE_REG_MODE << 1) | 1)
    bl      ace_byte
    tbnz    w0, #0, 2f
    add     w6, w6, #0x100

2:  orr     w1, rSDA, #PIN_LOW          // STOP
    str     w1, [rPINS]
    bl      ace_delay_half
    bl      ace_scl_high
    str     rSDA, [rPINS]

3:  mov     x0, #T_GAP
    bl      ace_delay
    subs    w7, w7, #1
    b.ne    1b

ace_done:
    str     rSDA0, [rPINS]
    str     rSCL0, [rPINS, #4]
    dsb     sy

    mov     w0, w6
    ret     x17

// Sends the upper 8 of the 9 bits in w3 and listens during the last one, which
// releases SDA.  SCL is low before and after.  Bit 0 of w0 = 0: acknowledged.
ace_byte:
    mov     x16, x30
    mov     w4, #9
1:  tst     w3, #0x100
    orr     w1, rSDA, #PIN_LOW
    csel    w1, rSDA, w1, ne
    str     w1, [rPINS]
    bl      ace_delay_half
    bl      ace_scl_high
    ldr     w5, [rPINS]
    bl      ace_scl_low
    lsl     w3, w3, #1
    subs    w4, w4, #1
    b.ne    1b
    mov     w0, w5
    ret     x16

// Releases SCL and waits until it is high, then half a period.  Does not return
// if it stays low.
ace_scl_high:
    str     rSCL, [rPINS, #4]
    mrs     x1, CNTPCT_EL0
1:  isb
    mrs     x2, CNTPCT_EL0
    ldr     w0, [rPINS, #4]
    tbnz    w0, #0, ace_delay_half
    sub     x0, x2, x1
    cmp     x0, #T_STRETCH
    b.hs    ace_done
    sub     x0, x2, x14
    cmp     x0, #T_TOTAL
    b.lo    1b
    b       ace_done

ace_scl_low:
    orr     w1, rSCL, #PIN_LOW
    str     w1, [rPINS, #4]
ace_delay_half:
    mov     x0, #T_HALF
// waits x0 ticks
ace_delay:
    dsb     sy
    isb
    mrs     x1, CNTPCT_EL0
1:  isb
    mrs     x2, CNTPCT_EL0
    sub     x2, x2, x1
    cmp     x2, x0
    b.lo    1b
    ret
