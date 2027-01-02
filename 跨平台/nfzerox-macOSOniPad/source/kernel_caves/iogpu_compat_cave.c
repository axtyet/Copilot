/*
 * iogpu_compat_cave.c - v45: macOS -> iPadOS IOSurface/IOGPU userclient ABI bridge
 * for A12 (39-bit VA) kernels where patch_rosetta/VA47 is not enabled.
 *
 * The v44 kernel left IOGPUDeviceUserClient::externalMethod and IOGPU::newUserClient
 * untranslated, so macOS 27 IOGPU.framework/Metal could not open a GPU device;
 * WindowServer then timed out after 30s in WSSystemCanCompositeWithMetal and aborted.
 * These hooks are the GPU/IOSurface subset of rosetta_cave.c, installed independently
 * of the x86_64/Rosetta/47-bit-VA support.
 */

#include <stdint.h>

extern uint8_t k_iosurface_table_page[];
extern char k_iosurface_ext_resume[];
extern char k_iogpu_ext_resume[];
extern char k_iogpu_nuc_resume[];

/* Returns (1ULL<<32)|kr if short-circuited, else mapped selector in low 32 bits. */
__attribute__((used, noinline))
uint64_t cave_iosurface_map_sel_c(uint32_t sel) {
    if (sel < 0x2Bu) return sel;
    if (sel == 0x2Bu) return (1ULL << 32) | 0u;
    if (sel == 0x2Cu) return (1ULL << 32) | 1u;
    if (sel == 0x2Du) return 0x2Bu;
    if (sel == 0x2Eu) return (1ULL << 32) | 1u;
    if (sel == 0x2Fu) return 0x2Cu;
    if (sel >= 0x31u && sel <= 0x37u) return sel - 3u;
    if (sel == 0x39u) return 0x36u;
    if (sel == 0x3Du) return 0x3Au;
    return sel;
}

__attribute__((naked)) void cave_iosurface_ext_method(void) {
    __asm__ volatile(
        "pacibsp\n"
        "stp    x29, x30, [sp, #-0x50]!\n"
        "stp    x0, x1, [sp, #0x10]\n"
        "stp    x2, x3, [sp, #0x20]\n"
        "stp    x4, x5, [sp, #0x30]\n"
        "stp    x6, x7, [sp, #0x40]\n"
        "mov    w0, w1\n"
        "bl     cave_iosurface_map_sel_c\n"
        "tbnz   x0, #32, 1f\n"
        "mov    w8, w0\n"
        "ldp    x0, x1, [sp, #0x10]\n"
        "mov    w1, w8\n"
        "ldp    x2, x3, [sp, #0x20]\n"
        "ldp    x4, x5, [sp, #0x30]\n"
        "ldp    x6, x7, [sp, #0x40]\n"
        "ldp    x29, x30, [sp], #0x50\n"
        "autibsp\n"
        "adrp   x8, k_iosurface_table_page\n"
        "b      k_iosurface_ext_resume\n"
    "1:\n"
        "mov    w0, w0\n"
        "ldp    x29, x30, [sp], #0x50\n"
        "retab\n"
    );
}

__attribute__((used, noinline))
uint64_t cave_iogpu_map_sel_c(uint32_t sel, void *args) {
    if (sel == 3u) {
        if (args) {
            uint8_t *out = *(uint8_t **)((uint8_t *)args + 0x58);
            uint32_t osz = *(uint32_t *)((uint8_t *)args + 0x60);
            if (out && osz >= 16u) {
                for (uint32_t i = 0; i < 16u; i++) out[i] = 0;
            }
        }
        return (1ULL << 32) | 0u;
    }
    if (sel >= 0x04u && sel <= 0x09u) return sel - 1u;
    if (sel >= 0x0Eu && sel <= 0x11u) return sel - 2u;
    if ((sel >= 0x15u && sel <= 0x19u) || (sel >= 0x1Bu && sel <= 0x23u) ||
        (sel >= 0x25u && sel <= 0x3Bu)) {
        return sel - 4u;
    }
    return sel;
}

__attribute__((naked)) void cave_iogpu_ext_method(void) {
    __asm__ volatile(
        "pacibsp\n"
        "stp    x29, x30, [sp, #-0x50]!\n"
        "stp    x0, x1, [sp, #0x10]\n"
        "stp    x2, x3, [sp, #0x20]\n"
        "stp    x4, x5, [sp, #0x30]\n"
        "stp    x6, x7, [sp, #0x40]\n"
        "mov    w0, w1\n"
        "mov    x1, x2\n"
        "bl     cave_iogpu_map_sel_c\n"
        "tbnz   x0, #32, 1f\n"
        "mov    w9, w0\n"
        "ldp    x0, x1, [sp, #0x10]\n"
        "mov    w1, w9\n"
        "ldp    x2, x3, [sp, #0x20]\n"
        "ldp    x4, x5, [sp, #0x30]\n"
        "ldp    x6, x7, [sp, #0x40]\n"
        "ldp    x29, x30, [sp], #0x50\n"
        "autibsp\n"
        "mov    w8, #0x2c2\n"
        "b      k_iogpu_ext_resume\n"
    "1:\n"
        "mov    w0, w0\n"
        "ldp    x29, x30, [sp], #0x50\n"
        "retab\n"
    );
}

/* Accept macOS IOGPUDeviceCreateWithOptions userclient type=5 (bit 2 set) -> iPadOS type=1. */
__attribute__((naked)) void cave_iogpu_new_user_client_type(void) {
    __asm__ volatile(
        "and    w9, w9, #0xfffffffb\n"
        "cmp    w9, #1\n"
        "b      k_iogpu_nuc_resume\n"
    );
}