/*
 * iomfb_compat_cave.c - v47: macOS 27.3.1 -> iPadOS 23H250 IOMobileFramebuffer swap ABI bridge.
 *
 * macOS 27.3.1 IOMobileFramebuffer.framework packs the per-frame swap record (selector 5,
 * _kern_SwapEnd) as 0x830 bytes.  The 23H250 kernel used by A12 (iPad11,3) declares the
 * IOExternalMethodDispatch structureInputSize as 0x588 and IOMobileFramebufferUserClient::
 * swap_submit rejects any other size, so every SwapEnd failed with e00002c2 before reaching
 * the H11P/Legacy provider and WindowServer never got a frame on screen.
 *
 * This cave converts the 0x830 record in place to the legacy 0x588 layout inside the kernel
 * structureInput buffer, immediately before s_swap_submit inspects it.  Old record offsets
 * are recovered from the new layout by the field-offset mapping below (record starts at
 * ref+0x18; verified against both IOMobileFramebuffer.framework builds and the 23H250
 * IOMobileFramebufferLegacy / IOMobileFramebufferShim swap_submit code).
 */

#include <stdint.h>

extern char k_iomfb_s_swap_submit_resume[];

/* All source offsets are higher than their destination, so an in-place copy must run
 * forward (low -> high); copying backwards would overwrite source bytes before they are read. */
static void iomfb_copy_forward(volatile uint8_t *dst, const volatile uint8_t *src, uint32_t n) {
    for (uint32_t i = 0; i < n; i++) {
        dst[i] = src[i];
    }
}

static void iomfb_zero(volatile uint8_t *dst, uint32_t n) {
    for (uint32_t i = 0; i < n; i++) {
        dst[i] = 0;
    }
}

__attribute__((used, noinline))
void cave_iomfb_convert_0830_0588(volatile uint8_t *p) {
    /*
     * Legacy (0x588) <- new (0x830) layout, both records starting at ref+0x18:
     *   0x000..0x097  unchanged (timestamps, event arrays, params, debug info)
     *   0x098..0x2cb  <- new +0x40   (swapID, layers, scale, ...)
     *   0x2cc..0x3f2  <- new +0x60   (gain map, layer flags, ...)
     *   0x3f3..0x3f9  zero           (new-only transition bytes)
     *   0x3fa..0x557  <- new +0x70   (ambient/CE/GCP, blit, secure flags, EDR comp)
     *   0x558..0x56f  <- new +0x1b0  (secure layer)
     *   0x570..0x587  LFC timestamps from new 0x811..0x828 (non-linear)
     *
     * Regions are processed in ascending destination order and each region is copied forward
     * (low -> high): all sources are above their destinations, so forward copy is overlap-safe,
     * and ascending region order keeps earlier destination writes below later source ranges.
     */
    iomfb_copy_forward(p + 0x098, p + 0x0d8, 0x234); /* +0x40 */
    iomfb_copy_forward(p + 0x2cc, p + 0x32c, 0x127); /* +0x60 */
    iomfb_zero(p + 0x3f3, 0x07);
    iomfb_copy_forward(p + 0x3fa, p + 0x46a, 0x15e); /* +0x70 */
    iomfb_copy_forward(p + 0x558, p + 0x708, 0x018); /* +0x1b0 */
    iomfb_zero(p + 0x572, 0x06);
    p[0x570] = p[0x811];
    p[0x571] = p[0x812];
    iomfb_copy_forward(p + 0x578, p + 0x819, 0x008);
    iomfb_copy_forward(p + 0x580, p + 0x821, 0x008);
}

/* x0 = IOExternalMethodArguments*: [args+0x30] = structureInput (swap record), [args+0x38] = size. */
__attribute__((used, noinline))
void cave_iomfb_swap_prepare_c(uint8_t *args) {
    if (!args) {
        return;
    }
    uint8_t *rec = *(uint8_t **)(args + 0x30);
    uint32_t size = *(uint32_t *)(args + 0x38);
    if (!rec || size != 0x830u) {
        return;
    }
    cave_iomfb_convert_0830_0588(rec);
}

__attribute__((naked)) void cave_iomfb_s_swap_submit(void) {
    __asm__ volatile(
        "pacibsp\n"
        "stp    x29, x30, [sp, #-0x60]!\n"
        "stp    x0, x1, [sp, #0x10]\n"
        "stp    x2, x3, [sp, #0x20]\n"
        "stp    x4, x5, [sp, #0x30]\n"
        "stp    x6, x7, [sp, #0x40]\n"
        "mov    x0, x2\n"
        "bl     cave_iomfb_swap_prepare_c\n"
        "ldp    x0, x1, [sp, #0x10]\n"
        "ldp    x2, x3, [sp, #0x20]\n"
        "ldp    x4, x5, [sp, #0x30]\n"
        "ldp    x6, x7, [sp, #0x40]\n"
        "ldp    x29, x30, [sp], #0x60\n"
        "b      k_iomfb_s_swap_submit_resume\n"
    );
}
