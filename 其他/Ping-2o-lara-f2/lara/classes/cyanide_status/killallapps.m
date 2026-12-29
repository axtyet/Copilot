//
//  killallapps.m
//

#import "killallapps.h"
#import "CYRemoteCompat.h"
#import "../../kexploit/TaskRop/RemoteCall.h"
#import "../../kexploit/TaskRop/pac.h"

#import <Foundation/Foundation.h>
#import <stdio.h>
#import <string.h>

// Runtime-only implementation: no static addresses or hardcoded offsets.
// Uses SpringBoard's own ObjC methods to ask running apps to exit, probing
// the selectors available on this iOS build.
static uint64_t gSBKillAppAddr = 0; // kept for state compatibility, unused

static uint64_t resolve_sb_workspace_kill_addr(void)
{
    return 0;
}

void killallapps_forget_remote_state(void)
{
    gSBKillAppAddr = 0;
}

// Best-effort: read up to maxLen bytes of a C string from a remote address
// using 64-bit remote reads. Used only for diagnostic logging — the kill
// itself doesn't need the bundle id in our address space.
static bool remote_read_cstr(uint64_t addr, char *buf, size_t maxLen)
{
    if (!addr || !buf || maxLen == 0) return false;
    size_t i = 0;
    while (i + 8 <= maxLen) {
        uint64_t word = remote_read64(addr + i);
        memcpy(buf + i, &word, 8);
        for (size_t k = 0; k < 8; k++) {
            if (buf[i + k] == '\0') return true;
        }
        i += 8;
    }
    buf[maxLen - 1] = '\0';
    return true;
}

// Bundle-id-based heuristic that distinguishes App-Switcher-visible apps
// from background extensions, widget renderers, and system UI services.
// `runningApplications` is too broad — it includes things like
// com.apple.chrono.WidgetRenderer-Default and com.apple.StickerKit.*, which
// aren't cards in the switcher.
//
// We tried filtering by SBMainSwitcherControllerCoordinator.recentAppLayouts
// instead — definitively correct, but on iOS 26 the +sharedInstance path
// blocked on heavy init and never returned for us. This is the pragmatic
// fallback: substring + exact denylist. False positives (skipping a real
// app) just mean it stays alive; false negatives (killing a non-switcher
// app) are the bug we're fixing.
static bool bid_is_skippable(const char *bid)
{
    if (!bid || !*bid) return true;

    static const char *deny_exact[] = {
        "com.roooot.lara",
        "com.apple.springboard",
        "com.apple.PineBoard",
        "com.apple.InCallService",
        "com.apple.AccessibilityUIServer",
        "com.apple.CarPlayTemplateUIHost",
        "com.apple.CarPlayTemplateUIHost.legacy",
        "com.apple.siri.IntelligentLight",
        "com.apple.mobilesms.compose",
        "com.apple.Passcode",
        "com.apple.PineBoard.tvOSPushScreen",
        NULL,
    };
    for (int i = 0; deny_exact[i]; i++) {
        if (strcmp(bid, deny_exact[i]) == 0) return true;
    }

    static const char *deny_sub[] = {
        "WidgetRenderer",
        "PickerService",
        "ExtensionService",
        "ViewService",
        "UIService",
        "UIHost",
        ".XPCService",
        ".extension",
        ".Extension",
        NULL,
    };
    for (int i = 0; deny_sub[i]; i++) {
        if (strstr(bid, deny_sub[i])) return true;
    }
    return false;
}

bool killallapps_apply_in_session(int *outKilled)
{
    if (outKilled) *outKilled = 0;

    uint64_t SBAC = r_class("SBApplicationController");
    if (!r_is_objc_ptr(SBAC)) {
        printf("[KILLALL] SBApplicationController class missing\n");
        return false;
    }
    uint64_t inst = r_msg2_main(SBAC, "sharedInstance", 0, 0, 0, 0);
    if (!r_is_objc_ptr(inst)) {
        printf("[KILLALL] sharedInstance nil\n");
        return false;
    }
    bool controllerKill = r_responds(inst, "killApplication:");
    uint64_t apps = r_msg2_main_retained(inst, "runningApplications");
    if (!apps) {
        printf("[KILLALL] runningApplications unavailable\n");
        return false;
    }
    uint64_t count = r_msg2_main(apps, "count", 0, 0, 0, 0);
    printf("[KILLALL] running apps=%llu\n", count);
    if (count == 0) { r_release(apps); return true; }
    if (count > 256) {
        printf("[KILLALL] absurd count=%llu, aborting\n", count);
        r_release(apps);
        return false;
    }

    int killed = 0;
    int skipped = 0;
    bool unknown = false;
    bool anyMethod = controllerKill;
    for (uint64_t i = 0; i < count; i++) {
        uint64_t app = r_msg2_main(apps, "objectAtIndex:", i, 0, 0, 0);
        if (!r_is_objc_ptr(app)) continue;
        uint64_t bid = r_msg2_main(app, "bundleIdentifier", 0, 0, 0, 0);
        if (!r_is_objc_ptr(bid)) continue;

        char bidBuf[128] = {0};
        uint64_t cstr = r_msg2_main(bid, "UTF8String", 0, 0, 0, 0);
        if (!cstr) continue;
        if (!remote_read_cstr(cstr, bidBuf, sizeof(bidBuf))) continue;
        if (!bidBuf[0]) continue;

        if (bid_is_skippable(bidBuf)) {
            skipped++;
            printf("[KILLALL] skip bid='%s' (denylist)\n", bidBuf);
            continue;
        }

        bool sent = false;
        if (controllerKill) {
            r_msg2_main(inst, "killApplication:", app, 0, 0, 0);
            sent = r_last_main_ok();
        } else if (r_responds(app, "terminateWithContext:")) {
            r_msg2_main(app, "terminateWithContext:", 0, 0, 0, 0);
            sent = r_last_main_ok();
        } else if (r_responds(app, "exitWithReason:")) {
            r_msg2_main(app, "exitWithReason:", 5, 0, 0, 0);
            sent = r_last_main_ok();
        } else if (r_responds(app, "_terminate")) {
            r_msg2_main(app, "_terminate", 0, 0, 0, 0);
            sent = r_last_main_ok();
        }
        if (!sent) {
            unknown = true;
            printf("[KILLALL] no exit method for bid='%s'; stopping\n", bidBuf);
            break;
        }
        anyMethod = true;
        killed++;
        printf("[KILLALL] killed bid='%s' app=0x%llx\n", bidBuf, app);
    }
    r_release(apps);
    if (outKilled) *outKilled = killed;
    printf("[KILLALL] done killed=%d skipped=%d%s\n", killed, skipped, unknown ? " (incomplete)" : "");
    return anyMethod && !unknown;
}
