/*
 * bt_btsync.c — Enable Broadcom BD_VSC_OP_BT_SYNC (0x16) in macOS bluetoothd.
 *
 * macOS bluetoothd zeroes out BTChipController::vsc_table[0x16]
 * (BD_VSC_OP_BT_SYNC) at init, causing Apple Pencil 2 hardware piconet clock
 * sync (HCI VSC 0xFD73) to fail with "VSC BD_VSC_OP_BT_SYNC, not supported".
 *
 * Dynamically locates BTChipController::getInstance()'s singleton pointer in
 * /usr/sbin/bluetoothd's __TEXT,__text at runtime (zero hardcoded build offsets),
 * and loads strictly via DYLD_INSERT_LIBRARIES in com.apple.bluetoothd.plist so
 * /usr/sbin/bluetoothd remains unmodified on disk (preserving its Apple cdhash
 * for System Keychain ACLs).
 *
 * Also translates the chip id of the BCM4377B2 (A12X iPads) into the one of the
 * BCM4377B3 (T2 Macs), the only BCM4377 that macOS bluetoothd knows.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <os/log.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>

/*
 * Suppress bluetoothd's "Bluetooth LE HID Activity" IOPMAssertionDeclareUserActivity
 * calls, which otherwise fire 20-30 ms into system sleep when Apple Pencil 2 is
 * paired/connected and immediately abort sleep back to FullWake. Real user input
 * (Magic Mouse/Keyboard/Trackpad/Touch) already declares activity via WindowServer.
 */
#define DYLD_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static struct { \
        const void *replacement; \
        const void *replacee; \
    } _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(unsigned long)&_replacement, \
        (const void *)(unsigned long)&_replacee \
    };

static IOReturn my_IOPMAssertionDeclareUserActivity(CFStringRef AssertionName,
                                                    IOPMUserActiveType userType,
                                                    IOPMAssertionID *AssertionID) {
    if (AssertionName && CFEqual(AssertionName, CFSTR("Bluetooth LE HID Activity"))) {
        if (AssertionID) *AssertionID = 0;
        return kIOReturnSuccess;
    }
    return IOPMAssertionDeclareUserActivity(AssertionName, userType, AssertionID);
}
DYLD_INTERPOSE(my_IOPMAssertionDeclareUserActivity, IOPMAssertionDeclareUserActivity)

/*
 * BCM4377B2 (A12X iPads).
 *
 * bluetoothd asks the controller for its chip id byte (Broadcom VSC 0xFC79, Read
 * Verbose Config Version Info) and looks it up in a table of the chips in Macs.
 * For the BCM4377 the table has only the id of the B3 (0x92), not 0x8F of the B2.
 * The chipset then stays at its default (1, BCM_4350C2) and bluetoothd stops with
 * "Unable to get macOS chipset ID", so Bluetooth is off for good. Report the id of
 * the B3 instead.
 *
 * The answer arrives on the Skywalk receive ring as an HCI Command Complete event,
 * with an 8 byte footer after it when the controller adds one:
 *   0E <length> <packets> 79 FC <status> <chip id> ... [footer]
 * seen on J320: 0E 0A 01 79 FC 00 8F FE FF FF 33 0B
 */
struct slot_prop { /* xnu <skywalk/os_channel.h>, private */
    uint16_t sp_flags;
    uint16_t sp_len;
    uint32_t sp_idx;
    uint64_t sp_ext_ptr;
    uint64_t sp_buf_ptr;
    uint64_t sp_mdata_ptr;
    uint32_t _sp_pad[8];
};
extern void *os_channel_get_next_slot(const void *ring, const void *slot, struct slot_prop *prop);

#define HCI_EVT_COMMAND_COMPLETE 0x0e
#define HCI_FOOTER_LEN           8
#define CHIP_ID_OFF              6
#define CHIP_ID_BCM4377B2        0x8f
#define CHIP_ID_BCM4377B3        0x92

static void *my_os_channel_get_next_slot(const void *ring, const void *slot, struct slot_prop *prop) {
    void *next = os_channel_get_next_slot(ring, slot, prop);
    if (!next || !prop || !prop->sp_buf_ptr) return next;

    const uint8_t *p = (const uint8_t *)(uintptr_t)prop->sp_buf_ptr;
    uint16_t len = prop->sp_len;
    static uint8_t answer[64];
    /* The exact length also rules out transmit slots: those report the size of the whole buffer. */
    if (len <= CHIP_ID_OFF || len > sizeof(answer)) return next;
    if (p[0] != HCI_EVT_COMMAND_COMPLETE || p[3] != 0x79 || p[4] != 0xfc || p[5] != 0) return next;
    if (len != 2 + p[1] && len != 2 + p[1] + HCI_FOOTER_LEN) return next;

    bool translate = p[CHIP_ID_OFF] == CHIP_ID_BCM4377B2;
    os_log(os_log_create("com.macosonipad.btsync", "init"),
           "Controller reports chip id 0x%{public}02x%{public}s", p[CHIP_ID_OFF],
           translate ? " (BCM4377B2), passing it on as BCM4377B3" : "");
    if (translate) {
        /* Leave the receive buffer alone: bluetoothd reads through the pointer in prop. */
        memcpy(answer, p, len);
        answer[CHIP_ID_OFF] = CHIP_ID_BCM4377B3;
        prop->sp_buf_ptr = (uintptr_t)answer;
    }
    return next;
}
DYLD_INTERPOSE(my_os_channel_get_next_slot, os_channel_get_next_slot)

#define BTD_CHIP_ID_OFF       0x368ULL
#define BTD_VSC_TABLE_DEF_OFF 0xa8ULL
#define BTD_VSC_OP_BT_SYNC    0x16u

static int64_t decode_adrp_page(uintptr_t pc, uint32_t insn) {
    uint32_t immlo = (insn >> 29) & 3u;
    uint32_t immhi = (insn >> 5) & 0x7ffffu;
    int64_t imm = (int64_t)((immhi << 2) | immlo);
    if (imm & (1LL << 20)) imm -= (1LL << 21);
    return (int64_t)(pc & ~0xfffULL) + (imm << 12);
}

/*
 * Locate BTChipController's singleton pointer dynamically by finding any
 * `bl <getInstance> ; ldr wR, [x0, #0x368]` site where `<getInstance>` has
 * the dispatch_once singleton pattern:
 *   adrp x8, page ; ldr x8, [x8, #once] ; cmn x8, #1 ; b.ne ...
 *   adrp x8, page ; ldr x0, [x8, #ptr]  ; ret
 */
static volatile uintptr_t *find_chip_ctrl_singleton(const struct mach_header_64 *mh) {
    unsigned long text_sz = 0;
    const uint8_t *text = getsectiondata(mh, "__TEXT", "__text", &text_sz);
    if (!text || text_sz < 64) return NULL;

    uintptr_t text_lo = (uintptr_t)text;
    uintptr_t text_hi = text_lo + (uintptr_t)text_sz;
    const uint32_t *insns = (const uint32_t *)text;
    size_t n = text_sz / 4;

    for (size_t i = 0; i + 1 < n; i++) {
        uint32_t w0 = insns[i];
        uint32_t w1 = insns[i + 1];
        /* bl <imm26> followed by ldr w?, [x0, #0x368] (imm12 = 0x368/4 = 0xda) */
        if ((w0 & 0xfc000000u) != 0x94000000u) continue;
        if ((w1 & 0xffffffe0u) != 0xb9436800u) continue;

        int64_t imm26 = (int64_t)(w0 & 0x03ffffffu);
        if (imm26 & (1LL << 25)) imm26 -= (1LL << 26);
        uintptr_t callee = text_lo + (uintptr_t)(i * 4) + (uintptr_t)(imm26 * 4);
        if (callee < text_lo || callee + 28 > text_hi) continue;

        const uint32_t *c = (const uint32_t *)callee;
        /* Verify dispatch_once singleton getter:
         *   [0] adrp x8, ...
         *   [1] ldr  x8, [x8, #imm]
         *   [2] cmn  x8, #1          (0xb100051f)
         *   [3] b.ne ...             ((w & 0xff00001f) == 0x54000001)
         *   [4] adrp x8, ...
         *   [5] ldr  x0, [x8, #imm]  ((w & 0xffc003ff) == 0xf9400100)
         *   [6] ret                  (0xd65f03c0)
         */
        if ((c[0] & 0x9f00001fu) != 0x90000008u) continue;
        if ((c[1] & 0xffc003ffu) != 0xf9400108u) continue;
        if (c[2] != 0xb100051fu) continue;
        if ((c[3] & 0xff00001fu) != 0x54000001u) continue;
        if ((c[4] & 0x9f00001fu) != 0x90000008u) continue;
        if ((c[5] & 0xffc003ffu) != 0xf9400100u) continue;
        if (c[6] != 0xd65f03c0u) continue;

        int64_t page = decode_adrp_page(callee + 16, c[4]);
        uint64_t off = (uint64_t)((c[5] >> 10) & 0xfffu) * 8ULL;
        return (volatile uintptr_t *)(uintptr_t)(page + (int64_t)off);
    }
    return NULL;
}

static void *btsync_thread(void *arg) {
    (void)arg;
    os_log_t log = os_log_create("com.macosonipad.btsync", "init");

    const struct mach_header_64 *bt_mh = NULL;
    uint32_t cnt = _dyld_image_count();
    for (uint32_t i = 0; i < cnt; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, "/bluetoothd")) {
            bt_mh = (const struct mach_header_64 *)_dyld_get_image_header(i);
            break;
        }
    }
    if (!bt_mh) return NULL;

    volatile uintptr_t *singleton_ptr = find_chip_ctrl_singleton(bt_mh);
    if (!singleton_ptr) {
        os_log_error(log, "Could not dynamically locate BTChipController singleton in bluetoothd");
        return NULL;
    }
    os_log(log, "Resolved BTChipController singleton at +0x%llx",
           (unsigned long long)((uintptr_t)singleton_ptr - (uintptr_t)bt_mh));

    int wait_iters = 0;
    for (;;) {
        uintptr_t ctrl = *singleton_ptr;
        if (ctrl > 0x100000000ULL) {
            volatile uint32_t *chip_id = (volatile uint32_t *)(ctrl + BTD_CHIP_ID_OFF);
            volatile uint8_t *vsc_table = (volatile uint8_t *)(ctrl + BTD_VSC_TABLE_DEF_OFF);
            if (*chip_id != 0 && vsc_table[1] == 1) {
                wait_iters = 0;
                if (vsc_table[BTD_VSC_OP_BT_SYNC] == 0) {
                    vsc_table[BTD_VSC_OP_BT_SYNC] = 1;
                    os_log(log, "Enabled BD_VSC_OP_BT_SYNC on BTChipController (chip_id=%u)",
                           *chip_id);
                }
                /* Already enabled: monitor at very low cadence (5 s) in case controller resets after sleep. */
                sleep(5);
                continue;
            }
        }
        /* Fast 50 ms poll for first 30 s of bringup, then back off to 500 ms when Bluetooth is off. */
        if (wait_iters < 600) {
            wait_iters++;
            usleep(50000);
        } else {
            usleep(500000);
        }
    }
    return NULL;
}

__attribute__((constructor))
static void init_btsync(void) {
    pthread_t th;
    if (pthread_create(&th, NULL, btsync_thread, NULL) == 0) {
        pthread_detach(th);
    }
}
