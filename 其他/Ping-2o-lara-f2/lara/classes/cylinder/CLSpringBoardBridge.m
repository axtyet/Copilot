//
//  CLSpringBoardBridge.m
//  lara-f2 — Cylinder port (MIT, ryannair05/Cylinder-Reborn)
//
//  Uses lara's RemoteCall through the existing Cyanide Home CHRemote helper
//  layer (ch_r_* namespaced). No exploit/offset/kernel code lives here.
//

#import "CLSpringBoardBridge.h"
#import "../cyanide_home/CHRemote.h"

#import <Foundation/Foundation.h>
#import <string.h>
#import <sys/sysctl.h>
#import <sys/time.h>

#define CL_SB_TIMEOUT 5
#define CL_HOOK_JOURNAL_KEY @"CylinderVisibilityHookJournal"

typedef struct {
    const char *cls;
    const char *sel;
} CLHookTarget;

static const CLHookTarget kCLHookTargets[] = {
    { "SBFolderView", "scrollViewDidScroll:" },
    { "SBFolderView", "iconVisibilityHandling" },
    { "SBFolderView", "updateVisibleColumnRangeWithTotalLists:columnsPerList:iconVisibilityHandling:" },
    { "SBFolderView", "performWhenScrollingEndsUsingBlock:" },
    { "SBFolderView", "isScrolling" },
    { "SBFolderView", "getLeadingVisiblePageIndex:trailingVisiblePageIndex:" },
    { "SBFolderView", "iconListViewForPageIndex:" },
    { "SBFolderView", "_scrollOffsetForPageAtIndex:" },
    { "SBFolderView", "_addScrollingCompletionBlock:" },
    { "SBIconListView", "willRemoveSubview:" },
    { "SBIconListView", "didAddSubview:" },
    { "SBIconListView", "setIconsNeedLayout" },
    { "SBIconListView", "maximumIconCount" },
    { "SBIconListView", "iconColumnsForCurrentOrientation" },
    { "SBIconListView", "iconRowsForCurrentOrientation" },
    { "SBIconListView", "enumerateIconViewsUsingBlock:" },
    { "SBIconListView", "coordinateForIcon:" },
    { "SBIconListView", "originForIconAtCoordinate:" },
    { "SBIconView", "prepareToCrossfadeImageWithView:anchorPoint:options:" },
    { "SBIconView", "cleanupAfterCrossfade" },
    { "SBFluidSwitcherViewController", "_temporarilyHideMatchMovedZoomDownAnimationViewAnimated:" },
    { "SpringBoard", "applicationDidFinishLaunching:" },
    { "SBIconScrollView", NULL },
};

static void cl_bridge_msg(char *out, int cap, NSString *text)
{
    if (!out || cap <= 0) return;
    snprintf(out, (size_t)cap, "%s", text ? text.UTF8String : "");
}

static uint64_t cl_boot_session_hash(void)
{
    char buf[64] = {0};
    size_t size = sizeof(buf) - 1;
    if (sysctlbyname("kern.bootsessionuuid", buf, &size, NULL, 0) != 0) {
        struct timeval bootTime = {0};
        size_t ts = sizeof(bootTime);
        if (sysctlbyname("kern.boottime", &bootTime, &ts, NULL, 0) != 0) return 0;
        return (uint64_t)bootTime.tv_sec;
    }
    uint64_t h = 1469598103934665603ULL;
    for (size_t i = 0; buf[i]; i++) {
        h ^= (uint8_t)buf[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static NSString *cl_hex64(uint64_t v)
{
    return [NSString stringWithFormat:@"%llx", v];
}

static uint64_t cl_unhex(id v)
{
    return [v isKindOfClass:NSString.class] ? strtoull([v UTF8String], NULL, 16) : 0;
}

int cl_sb_probe_hooks_json(char *out, int cap)
{
    if (!out || cap <= 0) return -1;
    out[0] = '\0';
    if (!ch_remote_get_session()) return -1;

    NSMutableArray *rows = [NSMutableArray array];
    size_t n = sizeof(kCLHookTargets) / sizeof(kCLHookTargets[0]);
    for (size_t i = 0; i < n; i++) {
        const char *clsName = kCLHookTargets[i].cls;
        const char *selName = kCLHookTargets[i].sel;
        uint64_t cls = r_class(clsName);
        uint64_t sel = selName ? r_sel(selName) : 0;
        uint64_t method = 0;
        uint64_t imp = 0;
        if (cls && sel) {
            method = r_dlsym_call(CL_SB_TIMEOUT, "class_getInstanceMethod",
                                  cls, sel, 0, 0, 0, 0, 0, 0);
            if (method) {
                imp = r_dlsym_call(CL_SB_TIMEOUT, "method_getImplementation",
                                   method, 0, 0, 0, 0, 0, 0, 0);
            }
        }
        [rows addObject:@{
            @"class": [NSString stringWithUTF8String:clsName],
            @"selector": selName ? [NSString stringWithUTF8String:selName] : @"",
            @"classFound": @(cls != 0),
            @"methodFound": @(method != 0),
            @"imp": imp ? cl_hex64(imp) : @"",
        }];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:rows options:0 error:nil];
    if (!data) return -1;
    NSString *json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    cl_bridge_msg(out, cap, json);
    return 0;
}

int cl_sb_visibility_install(char *msg, int cap)
{
    if (!ch_remote_get_session()) {
        cl_bridge_msg(msg, cap, @"No SpringBoard RemoteCall session.");
        return 0;
    }
    uint64_t cls = r_class("SBFolderView");
    uint64_t sel = r_sel("iconVisibilityHandling");
    uint64_t nsCls = r_class("NSObject");
    uint64_t nsSel = r_sel("isProxy");
    if (!cls || !sel || !nsCls || !nsSel) {
        cl_bridge_msg(msg, cap, @"SBFolderView.iconVisibilityHandling or NSObject.isProxy unavailable.");
        return 0;
    }
    uint64_t method = r_dlsym_call(CL_SB_TIMEOUT, "class_getInstanceMethod",
                                   cls, sel, 0, 0, 0, 0, 0, 0);
    uint64_t donorMethod = r_dlsym_call(CL_SB_TIMEOUT, "class_getInstanceMethod",
                                        nsCls, nsSel, 0, 0, 0, 0, 0, 0);
    if (!method || !donorMethod) {
        cl_bridge_msg(msg, cap, @"Method lookup failed.");
        return 0;
    }
    uint64_t donorImp = r_dlsym_call(CL_SB_TIMEOUT, "method_getImplementation",
                                     donorMethod, 0, 0, 0, 0, 0, 0, 0);
    uint64_t oldImp = r_dlsym_call(CL_SB_TIMEOUT, "method_getImplementation",
                                   method, 0, 0, 0, 0, 0, 0, 0);
    if (!donorImp) {
        cl_bridge_msg(msg, cap, @"Could not read NSObject.isProxy IMP.");
        return 0;
    }
    if (oldImp == donorImp) {
        cl_bridge_msg(msg, cap, @"Visibility hook already installed.");
        return 2;
    }

    int pid = remote_call_current_pid();
    NSDictionary *journal = @{
        @"pid": @(pid),
        @"boot": @(cl_boot_session_hash()),
        @"method": cl_hex64(method),
        @"oldImp": cl_hex64(oldImp),
        @"newImp": cl_hex64(donorImp),
    };
    [[NSUserDefaults standardUserDefaults] setObject:journal forKey:CL_HOOK_JOURNAL_KEY];

    r_dlsym_call(CL_SB_TIMEOUT, "method_setImplementation",
                 method, donorImp, 0, 0, 0, 0, 0, 0);
    uint64_t readback = r_dlsym_call(CL_SB_TIMEOUT, "method_getImplementation",
                                     method, 0, 0, 0, 0, 0, 0, 0);
    if (readback != donorImp) {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:CL_HOOK_JOURNAL_KEY];
        cl_bridge_msg(msg, cap, [NSString stringWithFormat:@"Install verification failed (readback=0x%llx).", readback]);
        return 0;
    }
    cl_bridge_msg(msg, cap, [NSString stringWithFormat:@"Installed SBFolderView.iconVisibilityHandling -> 0 (oldIMP=0x%llx).", oldImp]);
    return 1;
}

static NSDictionary *cl_valid_journal(void)
{
    NSDictionary *j = [[NSUserDefaults standardUserDefaults] dictionaryForKey:CL_HOOK_JOURNAL_KEY];
    if (![j isKindOfClass:NSDictionary.class]) return nil;
    int pid = remote_call_current_pid();
    if (pid <= 0) return nil;
    if ([j[@"pid"] intValue] != pid) return nil;
    if ([j[@"boot"] unsignedLongLongValue] != cl_boot_session_hash()) return nil;
    return j;
}

int cl_sb_visibility_installed(void)
{
    return cl_valid_journal() ? 1 : 0;
}

int cl_sb_visibility_restore(char *msg, int cap)
{
    if (!ch_remote_get_session()) {
        cl_bridge_msg(msg, cap, @"No SpringBoard RemoteCall session.");
        return 0;
    }
    NSDictionary *j = cl_valid_journal();
    if (!j) {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:CL_HOOK_JOURNAL_KEY];
        cl_bridge_msg(msg, cap, @"No visibility hook journaled for this SpringBoard.");
        return 2;
    }
    uint64_t method = cl_unhex(j[@"method"]);
    uint64_t oldImp = cl_unhex(j[@"oldImp"]);
    uint64_t newImp = cl_unhex(j[@"newImp"]);
    uint64_t current = r_dlsym_call(CL_SB_TIMEOUT, "method_getImplementation",
                                    method, 0, 0, 0, 0, 0, 0, 0);
    if (current != newImp) {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:CL_HOOK_JOURNAL_KEY];
        cl_bridge_msg(msg, cap, @"Method IMP changed by something else; journal cleared.");
        return 0;
    }
    r_dlsym_call(CL_SB_TIMEOUT, "method_setImplementation",
                 method, oldImp, 0, 0, 0, 0, 0, 0);
    uint64_t readback = r_dlsym_call(CL_SB_TIMEOUT, "method_getImplementation",
                                     method, 0, 0, 0, 0, 0, 0, 0);
    if (readback != oldImp) {
        cl_bridge_msg(msg, cap, [NSString stringWithFormat:@"Restore verification failed (readback=0x%llx).", readback]);
        return 0;
    }
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:CL_HOOK_JOURNAL_KEY];
    cl_bridge_msg(msg, cap, @"Restored SBFolderView.iconVisibilityHandling.");
    return 1;
}
