/*
 * s2idle_cave.c - keeps late interrupts from ending the sleep of patch_s2idle_sleep().
 *
 * That sleep is a WFI of the boot CPU. Any unmasked interrupt ends it, and every end is a full wake with the display
 * on. About 44 ms after the drivers have powered their devices down one more interrupt comes, and often the CPU sleeps
 * already. It does no harm as long as a CPU still takes interrupts.
 *
 *   s2idle_settle  runs right before the boot CPU goes down. It leaves interrupts on for SETTLE_MS more, so that the
 *                  drivers can take what is still on its way.
 *   s2idle_after   runs in the trampoline when WFI has ended, and notes which interrupt lines did it.
 *   s2idle_woke    runs in IOCPUSleepKernel() before the other CPUs start. If the sleep ended within EARLY_MS, it goes
 *                  back to sleep instead of waking the system up, RETRIES times at most.
 *
 * The kernel log then says what happened, with a text that the kernel has already (log show knows only those):
 *   PMRD: component trace point 0x00 data <ISR_EL1>    0x80 = an interrupt line, 0x40 = FIQ (timer, IPI)
 *   PMRD: component trace point 0x400 + line data <x>  this line fired while s2idle_settle waited (first time only)
 *   PMRD: component trace point 0x800 + line data <x>  this line was active when the sleep ended
 * x is the time in microseconds since the wait or the sleep began, 0xffffff at most, and in the top 8 bits the CPUs
 * that the line goes to. Lines 260..263 (0x904..0x907 after a sleep) are the SMC on A12X and A12Z: buttons, lid,
 * charger.
 */

#include <stdint.h>

#define SETTLE_MS 50
#define EARLY_MS 100
#define RETRIES 8

#define TICKS_PER_US 24ull /* the system counter runs at 24 MHz */
#define TICKS_PER_MS (1000 * TICKS_PER_US)
#define LOOK_US 40

/* Registers of the interrupt controller (AIC version 1) */
#define AIC_INFO 0x0004
#define AIC_TARGET_CPU 0x3000
#define AIC_MASK_SET 0x4100 /* reads as the masked lines */
#define AIC_HW_STATE 0x4200
#define MAX_WORDS 32

extern uint8_t *volatile k_aic_base;       /* stored by the hook in AppleInterruptController::start */
extern volatile uint32_t k_is_quiescing;   /* what ml_set_is_quiescing() sets */
extern const char k_component_fmt[];       /* "PMRD: component trace point 0x%02x data 0x%08x\n" */
extern void k_trace_point(void *root_domain, uint32_t point);
extern uint8_t k_os_log_default[];
extern void k_os_log_with_args(void *log, uint8_t type, const char *fmt, void *args, void *caller);
extern uint8_t k_sleep_boot_cpu[];         /* a place in IOCPUSleepKernel(), see s2idle_woke */

static uint32_t g_seen[MAX_WORDS];         /* lines that s2idle_settle has logged */
static uint32_t g_woke[MAX_WORDS];         /* lines at the end of the sleep */
static uint64_t g_settled;                 /* time when s2idle_settle was done */
static uint64_t g_slept;
static uint32_t g_isr;
static uint32_t g_tries;

static inline uint64_t now(void) {
    uint64_t t;
    __asm__ volatile("isb\n mrs %0, cntvct_el0" : "=r"(t));
    return t;
}

static inline uint32_t aic_read(uint8_t *aic, uint32_t off) {
    return *(volatile uint32_t *)(aic + off);
}

/* The lines of one word that ask for an interrupt and are not masked */
static inline uint32_t active_lines(uint8_t *aic, uint32_t word) {
    return aic_read(aic, AIC_HW_STATE + 4 * word) & ~aic_read(aic, AIC_MASK_SET + 4 * word);
}

static uint32_t aic_words(uint8_t *aic) {
    uint32_t words = aic ? (aic_read(aic, AIC_INFO) & 0xffff) / 32 : 0;
    return words < MAX_WORDS ? words : MAX_WORDS;
}

/* IOLog() for this file. The kernel drops texts of a caller that is in none of its images, as these functions are. */
static void s2idle_log(uint64_t point, uint64_t data) {
    uint64_t args[2] = {point, data};

    k_os_log_with_args(k_os_log_default, 0, k_component_fmt, args, k_sleep_boot_cpu);
}

static void log_lines(uint32_t base, uint32_t word, uint32_t lines, uint64_t ticks) {
    uint64_t us = ticks / TICKS_PER_US;
    for (uint32_t line = word * 32; lines; line++, lines >>= 1)
        if (lines & 1)
            s2idle_log(base + line,
                       (us < 0xffffff ? us : 0xffffff) | aic_read(k_aic_base, AIC_TARGET_CPU + 4 * line) << 24);
}

/* Instead of tracePoint(0x19) in IOCPUSleepKernel(): the other CPUs are off, interrupts are on. */
void s2idle_settle(void *root_domain, uint32_t point) {
    uint8_t *aic = k_aic_base;
    uint32_t words = aic_words(aic);
    uint32_t fired[MAX_WORDS];
    uint64_t start = now();
    uint64_t daif;

    __asm__ volatile("mrs %0, daif" : "=r"(daif));
    for (uint32_t i = 0; i < words; i++)
        g_seen[i] = 0;
    do {
        /* Hold interrupts back for a moment, so that a line that fires now can be seen. Then its driver gets it. */
        uint64_t t = now();
        __asm__ volatile("msr daifset, #2");
        while (now() - t < LOOK_US * TICKS_PER_US)
            ;
        for (uint32_t i = 0; i < words; i++)
            fired[i] = active_lines(aic, i);
        t = now() - start;
        __asm__ volatile("msr daif, %0\n isb" : : "r"(daif));

        for (uint32_t i = 0; i < words; i++) {
            log_lines(0x400, i, fired[i] & ~g_seen[i], t);
            g_seen[i] |= fired[i];
        }
    } while (now() - start < SETTLE_MS * TICKS_PER_MS);

    k_trace_point(root_domain, point);
    g_settled = now();
}

/* Called by the trampoline when WFI has ended, interrupts are off. */
void s2idle_after(uint64_t isr) {
    uint8_t *aic = k_aic_base;
    uint32_t words = aic_words(aic);

    g_isr = (uint32_t)isr;
    g_slept = now() - g_settled;
    for (uint32_t i = 0; i < words; i++)
        g_woke[i] = active_lines(aic, i);
}

/* Returns 1 if the boot CPU shall sleep again. */
uint32_t s2idle_report(void *root_domain, uint32_t point) {
    uint32_t words = aic_words(k_aic_base);

    k_trace_point(root_domain, point);
    s2idle_log(0, g_isr);
    for (uint32_t i = 0; i < words; i++)
        log_lines(0x800, i, g_woke[i], g_slept);

    if (g_slept < EARLY_MS * TICKS_PER_MS && g_tries < RETRIES) {
        g_tries++;
        k_is_quiescing = 1;
        __asm__ volatile("dmb ish");
        return 1;
    }
    g_tries = 0;
    return 0;
}

/*
 * s2idle_woke: instead of tracePoint(0x23) in IOCPUSleepKernel(), the first step after the sleep. The way back to sleep
 * is a jump to the place in the same function where it begins to put the boot CPU to sleep (all it needs there is in
 * registers that a call keeps).
 */
__asm__(
    ".text\n"
    ".globl s2idle_woke\n"
    ".p2align 2\n"
    "s2idle_woke:\n"
    "    stp x29, x30, [sp, #-16]!\n"
    "    mov x29, sp\n"
    "    bl s2idle_report\n"
    "    ldp x29, x30, [sp], #16\n"
    "    cbnz w0, 1f\n"
    "    ret\n"
    "1:  b k_sleep_boot_cpu\n");
