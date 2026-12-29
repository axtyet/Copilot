//
//  ch_layout.m
//  Verbatim port of kolbicz layout tweaks dock_and_home_spacing.m and
//  dock_and_homescreen_scaling.m, retargeted to our remote_objc / RemoteCall
//  helpers. The session is assumed already open (we're called under
//  settings_rc_lock with g_springboard_rc_ready=1), so init/destroy bookends
//  from the original sources are dropped.
//


#import "CHome.h"
#import "CHInternal.h"
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <stdio.h>
#import <stdint.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>
#import <math.h>
#import <sys/sysctl.h>

// Two SpringBoard shapes ship in this binary:
//   iOS 18  — the upstream kolbicz path: SBIconController.iconManager
//             (an SBIconManager), .listLayoutProvider, .relayout +
//             layoutIconListsWithAnimationType:forceRelayout: as the apply
//             trigger.
//   iOS 26+ — Apple moved the home-screen object graph into the
//             SpringBoardHome framework. The icon manager class is now
//             SBHIconManager and its _listLayoutProvider ivar is nil-by-
//             default; layoutIconListsWithAnimationType:forceRelayout:
//             still exists but invoking it from RemoteCall crashes
//             SpringBoard (likely an internal state precondition that's
//             only true mid-run-loop). The iOS 26 path instead pulls the
//             provider from -[SBIconController listLayoutProvider] (which
//             redirects to ambientListLayoutProvider) and trusts the
//             setNeedsRelayout: + next CADisplayLink tick to pick up the
//             new layoutConfiguration values.
static int ds_layout_ios_major(void)
{
    static int cached = 0;
    if (cached) return cached;
    NSOperatingSystemVersion v = [[NSProcessInfo processInfo] operatingSystemVersion];
    cached = (int)v.majorVersion;
    return cached;
}

// Three ports live in this file:
//   < iOS 26 — upstream kolbicz config-mutation path
//   ≥ iOS 26 — the same shared layout configurations, then a rebuild of the
//     live pages (ds_layout26_apply_shared). New apps and pages follow it.
//   ≥ iOS 26 fallback — adjust each live SBIconListView, when the shared
//     configurations can't be reached. New pages come up at stock size.

typedef struct {
    double top;
    double left;
    double bottom;
    double right;
} RC_UIEdgeInsets;

typedef struct {
    double x;
    double y;
    double width;
    double height;
} RC_CGRect;

typedef struct {
    double width;
    double height;
    double scale;
    double cornerRadius;
} RC_SBIconImageInfo;

static uint64_t rc_safe_msg(uint64_t obj, const char *selname,
                            uint64_t a, uint64_t b, uint64_t c, uint64_t d)
{
    if (!obj) return 0;
    uint64_t sel = r_sel(selname);
    uint64_t rs  = r_sel("respondsToSelector:");
    if (!sel || !rs) return 0;
    if (!r_msg(obj, rs, sel, 0, 0, 0)) return 0;
    return r_msg(obj, sel, a, b, c, d);
}

// The setters below go through remote_objc's main-thread helpers, which
// check every setup step and release their invocations; the hand-built
// NSInvocations used here before were autoreleased on the RemoteCall thread,
// whose pool never drains, and leaked one per call. clsInv is unused now.
static void rc_force_manager_relayout(uint64_t mgr, uint64_t clsInv)
{
    (void)clsInv;
    if (!mgr) return;

    // setNeedsRelayout:YES — safe on both iOS 18 (SBIconManager) and iOS 26+
    // (SBHIconManager). Just an ivar setter on both.
    r_msg2_main(mgr, "setNeedsRelayout:", 1, 0, 0, 0);

    // -relayout: only iOS 18's SBIconManager exposes this. iOS 26's
    // SBHIconManager doesn't.
    if (ds_layout_ios_major() < 26 && r_responds(mgr, "relayout")) {
        r_msg2_main(mgr, "relayout", 0, 0, 0, 0);
    }

    // -layoutIconListsWithAnimationType:forceRelayout: — iOS 18 only.
    // On iOS 26+ the selector still exists but invoking it from RemoteCall
    // tore down SpringBoard in testing (likely an internal precondition
    // around UIUpdateScheduler). Skip; setNeedsRelayout:YES above plus the
    // next natural display refresh picks up the new layoutConfiguration.
    if (ds_layout_ios_major() < 26 &&
        r_responds(mgr, "layoutIconListsWithAnimationType:forceRelayout:")) {
        r_msg2_main(mgr, "layoutIconListsWithAnimationType:forceRelayout:", 0, 1, 0, 0);
    }
}

static uint64_t rc_list_layout_provider(uint64_t ctrl, uint64_t mgr)
{
    // Never -[SBIconController listLayoutProvider]: on iOS 26+ that is the
    // StandBy provider, not the Home Screen's.
    (void)ctrl;
    if (!mgr) return 0;
    return r_msg(mgr, r_sel("listLayoutProvider"), 0, 0, 0, 0);
}

static uint64_t rc_root_layout_config(uint64_t ctrl, uint64_t mgr)
{
    uint64_t prov = rc_list_layout_provider(ctrl, mgr);
    if (!prov) return 0;
    uint64_t cfstr = r_cfstr("SBIconLocationRoot");
    if (!cfstr) return 0;
    uint64_t layout = r_msg(prov, r_sel("layoutForIconLocation:"), cfstr, 0, 0, 0);
    if (!layout) return 0;
    return r_msg(layout, r_sel("layoutConfiguration"), 0, 0, 0, 0);
}

static bool rc_set_insets_on(uint64_t cfg, uint64_t clsInv,
                             const RC_UIEdgeInsets *insets)
{
    (void)clsInv;
    if (!cfg) return false;
    r_msg2_main_raw(cfg, "setPortraitLayoutInsets:", insets, sizeof(*insets),
                    NULL, 0, NULL, 0, NULL, 0);
    // false = the dispatch didn't complete; the setter may or may not have run.
    return r_last_main_ok();
}

// When async is true the invocation is fired onto SpringBoard's main thread
// WITHOUT waiting for it to finish. Setting the icon size makes SpringBoard
// regenerate every icon image, which takes several seconds; with waitUntilDone
// that stall lands on our worker thread and freezes the whole apply run. Firing
// it async lets SpringBoard do that work on its own thread in the background
// while the run continues. We retainArguments first so the invocation owns its
// target and the copied struct even after this function returns and the local
// buffer is freed.
static bool rc_set_icon_info_on(uint64_t cfg, uint64_t clsInv,
                                const RC_SBIconImageInfo *info, bool async)
{
    (void)clsInv;
    if (!cfg) return false;
    if (async) {
        // retainArguments inside: the invocation owns the copied struct.
        return r_msg2_main_raw_async(cfg, "setIconImageInfo:", info, sizeof(*info),
                                     NULL, 0, NULL, 0, NULL, 0);
    }
    r_msg2_main_raw(cfg, "setIconImageInfo:", info, sizeof(*info),
                    NULL, 0, NULL, 0, NULL, 0);
    // false = the dispatch didn't complete; the setter may or may not have run.
    return r_last_main_ok();
}

// The icon size SpringBoard uses natively on this device: 60 pt @2x on some
// iPhones, 64 pt @3x on others. Scaling a fixed 60 pt @2x made "98 %" really
// ~92 % on 64 pt devices, and rendered the icons at 2x on a 3x screen.
// The layout config only reports the native value until we change it, so it
// is remembered (per home/dock) next to the value we last set: when the config
// still holds our value (another run in the same SpringBoard session), the
// remembered native one is used instead of compounding the scale.
static bool rc_info_plausible(const RC_SBIconImageInfo *i)
{
    return i->width >= 30.0 && i->width <= 140.0 && i->height >= 30.0 && i->height <= 140.0 &&
           i->scale >= 1.0 && i->scale <= 4.0 && i->cornerRadius >= 0.0 && i->cornerRadius <= 50.0;
}

static bool rc_info_equal(const RC_SBIconImageInfo *a, const RC_SBIconImageInfo *b)
{
    return fabs(a->width - b->width) < 0.01 && fabs(a->height - b->height) < 0.01 &&
           fabs(a->scale - b->scale) < 0.01 && fabs(a->cornerRadius - b->cornerRadius) < 0.01;
}

static bool rc_read_stock_icon_info_from_folder(uint64_t provider, uint64_t excludeCfg, RC_SBIconImageInfo *out);

static NSString *rc_sysctl_string(const char *name)
{
    size_t len = 0;
    if (sysctlbyname(name, NULL, &len, NULL, 0) != 0 || len == 0 || len > 128) return @"unknown";
    char buf[129] = {0};
    if (sysctlbyname(name, buf, &len, NULL, 0) != 0 || buf[0] == '\0') return @"unknown";
    return [NSString stringWithUTF8String:buf] ?: @"unknown";
}

static NSString * const kRCIconInfoBaselineV2Key = @"LayoutIconInfoBaselineV2";

static NSString *rc_icon_info_record_key(NSString *location)
{
    static NSString *device = nil;
    static NSString *build = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        device = rc_sysctl_string("hw.machine");
        build = rc_sysctl_string("kern.osversion");
    });
    return [NSString stringWithFormat:@"%@|%@|%@", location ?: @"unknown", device, build];
}

static bool rc_info_from_array(id obj, RC_SBIconImageInfo *out)
{
    if (![obj isKindOfClass:[NSArray class]]) return false;
    NSArray *a = (NSArray *)obj;
    if (a.count != 4) return false;
    for (id v in a) if (![v isKindOfClass:[NSNumber class]]) return false;
    *out = (RC_SBIconImageInfo){ [a[0] doubleValue], [a[1] doubleValue],
                                 [a[2] doubleValue], [a[3] doubleValue] };
    return rc_info_plausible(out);
}

static NSArray<NSNumber *> *rc_array_from_info(const RC_SBIconImageInfo *i)
{
    return @[ @(i->width), @(i->height), @(i->scale), @(i->cornerRadius) ];
}

static NSDictionary *rc_icon_info_load_v2(NSString *location)
{
    NSDictionary *all = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kRCIconInfoBaselineV2Key];
    id rec = all[rc_icon_info_record_key(location)];
    if (![rec isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *d = (NSDictionary *)rec;
    if (![d[@"version"] isKindOfClass:[NSNumber class]] || [d[@"version"] integerValue] != 2) return nil;
    return d;
}

static void rc_icon_info_save_v2(NSString *location,
                                 const RC_SBIconImageInfo *native, bool verified,
                                 const RC_SBIconImageInfo *applied,
                                 const RC_SBIconImageInfo *prev, bool havePrev)
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSDictionary *existing = [d dictionaryForKey:kRCIconInfoBaselineV2Key];
    NSMutableDictionary *all = existing ? [existing mutableCopy] : [NSMutableDictionary dictionary];
    NSMutableDictionary *rec = [NSMutableDictionary dictionary];
    rec[@"version"] = @2;
    rec[@"location"] = location ?: @"unknown";
    rec[@"device"] = rc_sysctl_string("hw.machine");
    rec[@"build"] = rc_sysctl_string("kern.osversion");
    rec[@"native"] = rc_array_from_info(native);
    rec[@"verified"] = @(verified);
    rec[@"applied"] = rc_array_from_info(applied);
    if (havePrev && prev) rec[@"appliedPrev"] = rc_array_from_info(prev);
    all[rc_icon_info_record_key(location)] = rec;
    [d setObject:all forKey:kRCIconInfoBaselineV2Key];
    // A crash/respring right after Apply must not lose the native baseline,
    // otherwise the next run reads our already-scaled layout config as native
    // and compounds the scale.
    [d synchronize];
}

// The native geometry expected for this device class. Only used to recognize
// a pre-1.10 applied value and as the last-resort fallback; a readable config
// is still preferred. Read once on the main thread at launch
// (ch_layout_prepare_device_info): the icon resize runs on a
// background thread, where UIKit must not be called. Device type and screen
// scale don't change while the app runs.
static RC_SBIconImageInfo g_rc_expected_native;

void ch_layout_prepare_device_info(void)
{
    if (!NSThread.isMainThread) return;
    if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad)
        g_rc_expected_native = (RC_SBIconImageInfo){ 76.0, 76.0, 2.0, 17.1 };
    else if (UIScreen.mainScreen.scale >= 2.5)
        g_rc_expected_native = (RC_SBIconImageInfo){ 64.0, 64.0, 3.0, 14.4 };
    else
        g_rc_expected_native = (RC_SBIconImageInfo){ 60.0, 60.0, 2.0, 13.5 };
}

static RC_SBIconImageInfo rc_expected_native_icon_info(void)
{
    // Not prepared (shouldn't happen): the old fixed base, never UIKit off-main.
    if (g_rc_expected_native.width <= 0) return (RC_SBIconImageInfo){ 60.0, 60.0, 2.0, 13.5 };
    return g_rc_expected_native;
}

// The scaled icon info for `cfg` keyed by (location, device, build) using the
// versioned v2 baseline record so old contaminated unversioned defaults never
// defeat the stock Folder fallback or compound icon scaling.
static RC_SBIconImageInfo rc_scaled_icon_info_for_location(uint64_t provider, uint64_t cfg,
                                                           const char *location, double scale,
                                                           NSString *where, const char *tag,
                                                           const RC_SBIconImageInfo *cacheInfo,
                                                           bool haveCacheInfo)
{
    NSString *locKey = (location && location[0]) ? [NSString stringWithUTF8String:location] : where;
    NSDictionary *rec = rc_icon_info_load_v2(locKey);
    RC_SBIconImageInfo cur = {0}, native = {0}, applied = {0}, prev = {0}, savedNative = {0};
    RC_SBIconImageInfo expected = rc_expected_native_icon_info();
    bool curOK = cfg && r_responds(cfg, "iconImageInfo") &&
                 r_msg2_main_struct_ret(cfg, "iconImageInfo", &cur, sizeof(cur),
                                        NULL, 0, NULL, 0, NULL, 0, NULL, 0) &&
                 rc_info_plausible(&cur);
    bool haveSavedNative = rec && rc_info_from_array(rec[@"native"], &savedNative);
    bool savedVerified = haveSavedNative && [rec[@"verified"] boolValue];
    bool haveApplied = rec && rc_info_from_array(rec[@"applied"], &applied);
    bool havePrev = rec && rc_info_from_array(rec[@"appliedPrev"], &prev);
    bool matchesOurs = curOK &&
                       ((haveApplied && rc_info_equal(&cur, &applied)) ||
                        (havePrev && rc_info_equal(&cur, &prev)));
    // lara 1.9.0 and earlier always applied a 60 pt @2x base with a
    // 13.5 radius ratio, recording nothing. Compare against THIS device's
    // expected native width: an iPad's native 76 pt @2x must not be mistaken
    // for a slider-scaled 60 pt value.
    bool legacyApplied = curOK && !haveApplied && fabs(cur.scale - 2.0) < 0.01 &&
                         fabs(cur.height - cur.width) < 0.01 &&
                         fabs(cur.width - expected.width) > 0.01 &&
                         fabs(cur.cornerRadius - cur.width * (13.5 / 60.0)) < 0.05;

    RC_SBIconImageInfo stock = {0};
    bool haveFolderStock = false;
    bool curContaminated = curOK && fabs(cur.width - expected.width) > 0.5;
    if (!savedVerified || curContaminated || fabs(savedNative.width - expected.width) > 0.5) {
        haveFolderStock = rc_read_stock_icon_info_from_folder(provider, cfg, &stock);
        if (curContaminated) {
            ch_logf("[%s] %s stock probe: cur=%.1fx%.1f@%.0fx folder=%s(%.1fx%.1f@%.0fx) cache=%s(%.1fx%.1f@%.0fx) expected=%.1fx%.1f@%.0fx\n",
                    tag, locKey.UTF8String,
                    cur.width, cur.height, cur.scale,
                    haveFolderStock ? "ok" : "unavailable", stock.width, stock.height, stock.scale,
                    haveCacheInfo ? "ok" : "unavailable",
                    haveCacheInfo ? cacheInfo->width : 0.0,
                    haveCacheInfo ? cacheInfo->height : 0.0,
                    haveCacheInfo ? cacheInfo->scale : 0.0,
                    expected.width, expected.height, expected.scale);
        }
    }

    bool verified = false;
    const char *source;
    if (savedVerified && (!haveFolderStock || rc_info_equal(&savedNative, &stock) ||
                          fabs(savedNative.width - expected.width) <= 1.0)) {
        native = savedNative;
        verified = true;
        source = "verified baseline v2";
    } else if (haveFolderStock && (!curOK || !rc_info_equal(&stock, &cur))) {
        native = stock;
        verified = true;
        source = "stock folder config";
    } else if (haveCacheInfo && curContaminated && !rc_info_equal(cacheInfo, &cur) &&
               fabs(cacheInfo->width - expected.width) <= 2.0) {
        native = *cacheInfo;
        verified = (fabs(cacheInfo->width - expected.width) <= 0.5 &&
                    fabs(cacheInfo->scale - expected.scale) < 0.01);
        source = "icon cache stock fallback";
    } else if (matchesOurs && haveSavedNative &&
               (!curContaminated || fabs(savedNative.width - expected.width) <= 1.0)) {
        native = savedNative;
        verified = savedVerified;
        source = "remembered v2";
    } else if (legacyApplied) {
        native = haveSavedNative ? savedNative : expected;
        verified = false;
        source = "expected (config holds an older lara size; respring to re-read)";
    } else if (curOK) {
        native = cur;
        verified = (fabs(cur.width - expected.width) <= 1.0 &&
                    fabs(cur.scale - expected.scale) < 0.01);
        source = "layout config";
    } else if (haveSavedNative) {
        native = savedNative;
        verified = savedVerified;
        source = "remembered v2 (config unreadable)";
    } else {
        native = expected;
        verified = false;
        source = "fallback";
    }

    RC_SBIconImageInfo info = {
        .width        = native.width * scale,
        .height       = native.height * scale,
        .scale        = native.scale,
        .cornerRadius = native.cornerRadius * scale,
    };
    bool updatePrev = haveApplied && !rc_info_equal(&applied, &info);
    rc_icon_info_save_v2(locKey, &native, verified, &info,
                         updatePrev ? &applied : (havePrev ? &prev : NULL),
                         updatePrev || havePrev);
    ch_logf("[%s] native icon %.1fx%.1f@%.0fx r=%.1f (%s, verified=%d) -> %.1fx%.1f r=%.1f\n", tag,
           native.width, native.height, native.scale, native.cornerRadius, source,
           verified ? 1 : 0, info.width, info.height, info.cornerRadius);
    return info;
}

// True for the icon classes we resize: real app icons, PLUS the special dynamic
// app icons for Clock and Calendar (SBHClockApplicationIcon /
// SBHCalendarApplicationIcon on iOS 18's SpringBoardHome), which are NOT
// SBApplicationIcon subclasses and so were silently skipped — they stayed full
// size until the page was next laid out. Deliberately an allow-list: it excludes
// widgets (SBWidgetIcon), App Library pods (SBHLibraryPodCategoryIcon) and
// folders, which we must not touch (forcing a 60x60 image info on those asserts /
// is unwanted).
static bool rc_icon_is_resizable(uint64_t icon)
{
    if (!icon) return false;
    static const char *kClasses[] = {
        "SBApplicationIcon",
        "SBHClockApplicationIcon",
        "SBHCalendarApplicationIcon",
        NULL,
    };
    uint64_t selKind = r_sel("isKindOfClass:");
    for (int i = 0; kClasses[i]; i++) {
        uint64_t cls = r_class(kClasses[i]);
        if (cls && r_msg(icon, selKind, cls, 0, 0, 0)) return true;
    }
    return false;
}

// Eager resize of the live SBIconViews. setIconImageInfo: on the layout
// configuration alone is LAZY — a view only adopts the new size on its next
// natural relayout (a page swipe, or a touch on the dock). Setting it on the view
// itself plus -_updateAfterManualIconImageInfoChangeInvalidatingLayout: forces
// the change to show now. Done synchronously (waitUntilDone:YES) so the resize is
// applied before the run reports done. Only the app-icon classes above — never
// widgets/pods/folders.
//
// Cost is what makes this slow: every remote message is a RemoteCall round
// trip. Building a fresh NSInvocation per call costs ~9, so the two
// invocations are built once per run with their argument already set, and each
// icon only swaps the target and performs (4 round trips instead of ~18). The
// resizable-class check is cached per class.
typedef struct {
    uint64_t clsInv;
    RC_SBIconImageInfo info;
    uint64_t invInfo;     // retained, -setIconImageInfo: with info set
    uint64_t invUpdate;   // retained, -_updateAfterManual...: with YES set
    bool built;
    uint64_t selIcon, selSetTgt, selPerform, selInvoke;
    struct { uint64_t cls; bool resizable; } classCache[16];
    int nClassCache;
} RCResizeCtx;

static void rc_resize_ctx_init(RCResizeCtx *ctx, uint64_t clsInv, const RC_SBIconImageInfo *info)
{
    memset(ctx, 0, sizeof(*ctx));
    ctx->clsInv     = clsInv;
    ctx->info       = *info;
    ctx->selIcon    = r_sel("icon");
    ctx->selSetTgt  = r_sel("setTarget:");
    ctx->selPerform = r_sel("performSelectorOnMainThread:withObject:waitUntilDone:");
    ctx->selInvoke  = r_sel("invoke");
}

static void rc_resize_ctx_destroy(RCResizeCtx *ctx)
{
    uint64_t selRel = r_sel("release");
    if (ctx->invInfo)   r_msg(ctx->invInfo,   selRel, 0, 0, 0, 0);
    if (ctx->invUpdate) r_msg(ctx->invUpdate, selRel, 0, 0, 0, 0);
    ctx->invInfo = ctx->invUpdate = 0;
}

static bool rc_icon_is_resizable_cached(RCResizeCtx *ctx, uint64_t icon)
{
    if (!icon) return false;
    uint64_t cls = r_dlsym_call(R_TIMEOUT, "object_getClass", icon, 0, 0, 0, 0, 0, 0, 0);
    if (!cls) return false;
    for (int i = 0; i < ctx->nClassCache; i++) {
        if (ctx->classCache[i].cls == cls) return ctx->classCache[i].resizable;
    }
    bool resizable = rc_icon_is_resizable(icon);
    if (ctx->nClassCache < (int)(sizeof(ctx->classCache) / sizeof(ctx->classCache[0]))) {
        ctx->classCache[ctx->nClassCache].cls = cls;
        ctx->classCache[ctx->nClassCache].resizable = resizable;
        ctx->nClassCache++;
    }
    return resizable;
}

// Resize outcome for one icon view. Skipped = not a resizable app icon
// (folder/widget/pod) — deliberately untouched and NOT counted, so a dock
// that holds only folders doesn't read as a failure. Failed = resizable, but
// the calls didn't verifiably complete (a lost reply means the setter may
// never have run; counting it as resized anyway would let the step report
// success for icons that never changed).
typedef enum {
    RCResizeSkipped = 0,
    RCResizeFailed,
    RCResizeDone,
} RCResizeResult;

static RCResizeResult rc_resize_icon_view(RCResizeCtx *ctx, uint64_t iconView)
{
    if (!iconView) return RCResizeSkipped;
    uint64_t icon = r_msg(iconView, ctx->selIcon, 0, 0, 0, 0);
    if (!rc_icon_is_resizable_cached(ctx, icon)) return RCResizeSkipped;

    if (!ctx->built) {
        ctx->built = true;
        uint8_t yes = 1;
        ctx->invInfo   = r_invocation_retained(iconView, "setIconImageInfo:",
                                               &ctx->info, sizeof(ctx->info));
        ctx->invUpdate = r_invocation_retained(iconView,
                                               "_updateAfterManualIconImageInfoChangeInvalidatingLayout:",
                                               &yes, sizeof(yes));
    }
    if (!ctx->invInfo) return RCResizeFailed;   // no invocation: nothing was sent
    r_msg(ctx->invInfo, ctx->selSetTgt, iconView, 0, 0, 0);
    if (!r_last_call_ok()) return RCResizeFailed;
    r_msg(ctx->invInfo, ctx->selPerform, ctx->selInvoke, 0, 1, 0);
    if (!r_last_call_ok()) return RCResizeFailed;
    if (ctx->invUpdate) {
        // The layout-refresh follow-up is best-effort: the resize itself is
        // already applied, so a lost reply here doesn't uncount the icon.
        r_msg(ctx->invUpdate, ctx->selSetTgt, iconView, 0, 0, 0);
        if (r_last_call_ok())
            r_msg(ctx->invUpdate, ctx->selPerform, ctx->selInvoke, 0, 1, 0);
    }
    return RCResizeDone;
}

// The SBIconViews of one SBIconListView. The subviews snapshot is fetched and
// retained on main (calling -subviews off-main races the live view tree:
// EXC_ARM_PAC_FAIL), then read on the worker thread; the caller releases
// *retainedSubs once done with the views.
static int rc_list_view_icon_views(uint64_t listView, uint64_t *out, int cap,
                                   uint64_t *retainedSubs)
{
    *retainedSubs = 0;
    uint64_t clsIconView = r_class("SBIconView");
    if (!listView || !clsIconView) return 0;
    uint64_t subs = r_msg2_main_retained(listView, "subviews");
    if (!subs) return 0;
    *retainedSubs = subs;
    return r_array_items_of_class(subs, clsIconView, out, cap);
}

// Resize every RESIZABLE icon view of one list view; folders/widgets/pods are
// skipped and not counted. *outTotal grows by the number of resizable icons,
// so a list view with only folders reads as 0 of 0 (a no-op), not a failure.
// Returns how many were verifiably resized.
static int rc_refresh_list_view(RCResizeCtx *ctx, uint64_t listView, int *outTotal)
{
    enum { ICON_CAP = 256 };
    uint64_t views[ICON_CAP];
    uint64_t subs = 0;
    int n = rc_list_view_icon_views(listView, views, ICON_CAP, &subs);
    int resized = 0, resizable = 0;
    for (int i = 0; i < n; i++) {
        RCResizeResult r = rc_resize_icon_view(ctx, views[i]);
        if (r == RCResizeSkipped) continue;
        resizable++;
        if (r == RCResizeDone) resized++;
    }
    if (outTotal) *outTotal += resizable;
    if (subs) r_msg(subs, r_sel("release"), 0, 0, 0, 0);
    return resized;
}

static CHLayoutProgressHandler g_ds_layout_progress;

void ch_layout_set_progress_handler(CHLayoutProgressHandler handler)
{
    g_ds_layout_progress = [handler copy];
}

static void rc_report_progress(int pagesDone, int pagesTotal, int iconsDone, int iconsTotal)
{
    CHLayoutProgressHandler handler = g_ds_layout_progress;
    if (handler) handler(pagesDone, pagesTotal, iconsDone, iconsTotal);
}

static uint64_t rc_icon_controller(void)
{
    uint64_t cls = r_class("SBIconController");
    if (!cls) return 0;
    return r_msg(cls, r_sel("sharedInstance"), 0, 0, 0, 0);
}

static uint64_t rc_icon_manager_for(uint64_t ctrl)
{
    return ctrl ? r_msg(ctrl, r_sel("iconManager"), 0, 0, 0, 0) : 0;
}

static uint64_t rc_dock_list_view(uint64_t ctrl, uint64_t mgr)
{
    if (mgr) {
        uint64_t dock = rc_safe_msg(mgr, "dockListView", 0, 0, 0, 0);
        if (dock) return dock;
    }
    return ctrl ? rc_safe_msg(ctrl, "dockListView", 0, 0, 0, 0) : 0;
}

// The home-screen pages straight from the root folder view
// (rootFolderController -> folderView -> iconListViews): a handful of round
// trips. The fallback below walks every view of every SpringBoard window with
// main-thread hops (~20 round trips each, thousands of views), which was most
// of the resize time. Returns 0 when the direct path isn't available.
static int rc_root_page_list_views(uint64_t mgr, uint64_t *out, int cap)
{
    uint64_t clsListView = r_class("SBIconListView");
    if (!mgr || !clsListView) return 0;
    uint64_t rootFC = rc_safe_msg(mgr, "rootFolderController", 0, 0, 0, 0);
    if (!rootFC) rootFC = rc_safe_msg(mgr, "_rootFolderController", 0, 0, 0, 0);
    if (!rootFC) return 0;

    uint64_t selResponds = r_sel("respondsToSelector:");
    uint64_t folderView = 0;
    static const char *kFolderViewSels[] = { "folderView", "rootFolderView", "contentView", NULL };
    for (int i = 0; kFolderViewSels[i] && !folderView; i++) {
        uint64_t sel = r_sel(kFolderViewSels[i]);
        if (sel && r_msg(rootFC, selResponds, sel, 0, 0, 0))
            folderView = r_msg_main(rootFC, sel, 0, 0, 0, 0);
    }
    uint64_t selLists = r_sel("iconListViews");
    if (!folderView || !selLists || !r_msg(folderView, selResponds, selLists, 0, 0, 0)) return 0;

    uint64_t lists = r_msg2_main_retained(folderView, "iconListViews");
    if (!lists) return 0;
    int n = r_array_items_of_class(lists, clsListView, out, cap);
    r_release(lists);
    return n;
}

// Home pages (and possibly the dock and other list views, on the fallback
// path) for the resize and the iOS 26 transform.
static int rc_collect_home_list_views(uint64_t mgr, uint64_t *out, int cap, const char *tag)
{
    int n = rc_root_page_list_views(mgr, out, cap);
    if (n > 0) {
        ch_logf("[%s] %d page list view(s) via root folder view\n", tag, n);
        return n;
    }
    uint64_t clsListView = r_class("SBIconListView");
    n = ch_collect_views_in_windows_main(clsListView, out, cap);
    if (n == 0 && mgr) {
        uint64_t rootFC = rc_safe_msg(mgr, "rootFolderController", 0, 0, 0, 0);
        if (!rootFC) rootFC = rc_safe_msg(mgr, "_rootFolderController", 0, 0, 0, 0);
        if (rootFC) {
            uint64_t rv = rc_safe_msg(rootFC, "view", 0, 0, 0, 0);
            if (rv) n = ch_collect_views_main(rv, clsListView, out, cap);
        }
    }
    ch_logf("[%s] %d list view(s) via window walk (fallback)\n", tag, n);
    return n;
}

// The spacing setters below take relayout=false when called from
// ch_layout_apply_in_session, which forces one relayout after both:
// each forced relayout is a synchronous full grid relayout on SpringBoard's
// main thread, and the home and dock insets don't need one each.
static bool rc_home_spacing(double exL, double exR, double exT, double exB, bool relayout);
static bool rc_dock_spacing(double extraLeft, double extraRight, bool relayout);

bool ch_layout_home_spacing_in_session(double exL, double exR, double exT, double exB)
{
    return rc_home_spacing(exL, exR, exT, exB, true);
}

bool ch_layout_dock_spacing_in_session(double extraLeft, double extraRight)
{
    return rc_dock_spacing(extraLeft, extraRight, true);
}

static bool rc_home_spacing(double exL, double exR, double exT, double exB, bool relayout)
{
    ch_logf("[HSSPACE] ios=%d left=%.2f right=%.2f top=%.2f bottom=%.2f\n",
           ds_layout_ios_major(), exL, exR, exT, exB);
    uint64_t ctrl = rc_icon_controller();
    if (!ctrl) { ch_logf("[HSSPACE] SBIconController nil\n"); return false; }
    uint64_t mgr = rc_icon_manager_for(ctrl);
    uint64_t cfg = rc_root_layout_config(ctrl, mgr);
    if (!cfg) { ch_logf("[HSSPACE] root layoutConfiguration nil\n"); return false; }
    uint64_t clsInv = r_class("NSInvocation");
    if (!clsInv) return false;

    RC_UIEdgeInsets ins = {
        .top    = 60.0  + exT,
        .left   = 27.0  + exL,
        .bottom = 100.0 + exB,
        .right  = 27.0  + exR,
    };
    bool ok = rc_set_insets_on(cfg, clsInv, &ins);
    if (ok && relayout) rc_force_manager_relayout(mgr, clsInv);
    return ok;
}

static bool rc_dock_spacing(double extraLeft, double extraRight, bool relayout)
{
    ch_logf("[DOCKSPACE] ios=%d extraL=%.2f extraR=%.2f\n",
           ds_layout_ios_major(), extraLeft, extraRight);
    uint64_t ctrl = rc_icon_controller();
    if (!ctrl) return false;
    uint64_t mgr = rc_icon_manager_for(ctrl);
    uint64_t dock = rc_dock_list_view(ctrl, mgr);
    if (!dock) { ch_logf("[DOCKSPACE] dockListView nil\n"); return false; }
    uint64_t dockLayout = rc_safe_msg(dock, "layout", 0, 0, 0, 0);
    uint64_t dockCfg = dockLayout ? rc_safe_msg(dockLayout, "layoutConfiguration", 0, 0, 0, 0) : 0;
    if (!dockCfg) { ch_logf("[DOCKSPACE] dock layoutConfiguration nil\n"); return false; }
    uint64_t clsInv = r_class("NSInvocation");
    if (!clsInv) return false;

    RC_UIEdgeInsets ins = {
        .top    = 0.0,
        .left   = 16.0 + extraLeft,
        .bottom = 0.0,
        .right  = 16.0 + extraRight,
    };
    bool ok = rc_set_insets_on(dockCfg, clsInv, &ins);
    if (ok && relayout) rc_force_manager_relayout(mgr, clsInv);
    return ok;
}

bool ch_layout_home_scale_in_session(double scale)
{
    if (scale <= 0.0 || scale > 2.0) return false;
    ch_logf("[HSSCALE] ios=%d scale=%.2f\n", ds_layout_ios_major(), scale);
    uint64_t ctrl = rc_icon_controller();
    if (!ctrl) return false;
    uint64_t mgr = rc_icon_manager_for(ctrl);
    uint64_t cfg = rc_root_layout_config(ctrl, mgr);
    if (!cfg) return false;
    uint64_t clsInv = r_class("NSInvocation");
    if (!clsInv) return false;

    RC_SBIconImageInfo info = rc_scaled_icon_info_for_location(
        rc_list_layout_provider(ctrl, mgr), cfg, "SBIconLocationRoot",
        scale, @"Home", "HSSCALE", NULL, false);

    // Set the size on the root layout config (async, for persistence + future
    // relayouts), then eagerly resize the live icon views so the change shows
    // during the run. Right after the SBCustomizer arrange, the first
    // main-thread hop below waits for SpringBoard to finish its grid relayout
    // and the icon re-render this triggers.
    // Review F-29: the setter's dispatch status decides whether the new size
    // persists past the next relayout, so it is part of the result. A false
    // here is never retried: the dispatch may have been sent (reply lost), and
    // the eager resize below still runs either way.
    bool cfgOK = rc_set_icon_info_on(cfg, clsInv, &info, /*async=*/true);
    if (!cfgOK) {
        ch_logf("[HSSCALE] root layoutConfiguration setIconImageInfo: %s — "
               "the scale may revert on the next relayout\n",
               r_last_async_maybe_ran() ? "dispatch outcome unknown (may have run)"
                                        : "not dispatched");
    }

    enum { LV_CAP = 64, ICON_CAP = 1024 };
    uint64_t lvs[LV_CAP];
    int nlv = rc_collect_home_list_views(mgr, lvs, LV_CAP, "HSSCALE");

    // Pass 1: gather every page's icon views, so progress can be shown as
    // "N of total" rather than as elapsed time.
    uint64_t subsHeld[LV_CAP];
    int pageFirst[LV_CAP + 1];
    static uint64_t views[ICON_CAP];
    int npages = 0, nviews = 0;
    for (int i = 0; i < nlv && npages < LV_CAP; i++) {
        if (rc_safe_msg(lvs[i], "isDock", 0, 0, 0, 0)) continue;
        uint64_t subs = 0;
        int got = rc_list_view_icon_views(lvs[i], views + nviews, ICON_CAP - nviews, &subs);
        if (!subs) continue;
        subsHeld[npages] = subs;
        pageFirst[npages] = nviews;
        nviews += got;
        npages++;
    }
    pageFirst[npages] = nviews;
    rc_report_progress(0, npages, 0, nviews);

    // Pass 2: resize, reporting after each page. Folders/widgets/pods are
    // skipped and not counted, so their presence never reads as a failure.
    RCResizeCtx ctx;
    rc_resize_ctx_init(&ctx, clsInv, &info);
    int resized = 0, resizable = 0;
    for (int p = 0; p < npages; p++) {
        for (int i = pageFirst[p]; i < pageFirst[p + 1]; i++) {
            RCResizeResult r = rc_resize_icon_view(&ctx, views[i]);
            if (r == RCResizeSkipped) continue;
            resizable++;
            if (r == RCResizeDone) resized++;
        }
        rc_report_progress(p + 1, npages, pageFirst[p + 1], nviews);
    }
    rc_resize_ctx_destroy(&ctx);
    uint64_t selRel = r_sel("release");
    for (int p = 0; p < npages; p++) r_msg(subsHeld[p], selRel, 0, 0, 0, 0);

    ch_logf("[HSSCALE] resized %d of %d resizable icon view(s) on %d page(s)\n",
           resized, resizable, npages);
    // Success means the configuration setter was dispatched and every
    // resizable icon verifiably resized (0 of 0 is a no-op, not a failure); a
    // single lost reply fails the step honestly.
    return cfgOK && resized == resizable;
}

bool ch_layout_dock_scale_in_session(double scale)
{
    if (scale <= 0.0 || scale > 2.0) return false;
    ch_logf("[DOCKSCALE] ios=%d scale=%.2f\n", ds_layout_ios_major(), scale);
    uint64_t ctrl = rc_icon_controller();
    if (!ctrl) return false;
    uint64_t mgr = rc_icon_manager_for(ctrl);
    uint64_t dock = rc_dock_list_view(ctrl, mgr);
    if (!dock) return false;
    uint64_t dockLayout = rc_safe_msg(dock, "layout", 0, 0, 0, 0);
    uint64_t dockCfg = dockLayout ? rc_safe_msg(dockLayout, "layoutConfiguration", 0, 0, 0, 0) : 0;
    uint64_t clsInv = r_class("NSInvocation");
    if (!clsInv) return false;

    RC_SBIconImageInfo info = rc_scaled_icon_info_for_location(
        rc_list_layout_provider(ctrl, mgr), dockCfg, "SBIconLocationDock",
        scale, @"Dock", "DOCKSCALE", NULL, false);

    // Set the dock's icon size on its layout config (async), then eagerly resize
    // the live dock icon views so it shows during the run.
    // Review F-29: as for the home screen, a setter that wasn't (verifiably)
    // dispatched fails the step; never retried (it may have run).
    bool cfgOK = dockCfg && rc_set_icon_info_on(dockCfg, clsInv, &info, /*async=*/true);
    if (!cfgOK) {
        ch_logf("[DOCKSCALE] dock layoutConfiguration setIconImageInfo: %s — "
               "the scale may revert on the next relayout\n",
               !dockCfg ? "no layout configuration"
               : r_last_async_maybe_ran() ? "dispatch outcome unknown (may have run)"
                                          : "not dispatched");
    }

    RCResizeCtx ctx;
    rc_resize_ctx_init(&ctx, clsInv, &info);
    int total = 0;
    int touched = rc_refresh_list_view(&ctx, dock, &total);
    if (touched == 0 && total == 0) {
        // The dock list view yielded nothing resizable — either the dock
        // holds only folders (a legitimate no-op) or we resolved the wrong
        // view; scan the windows for another dock list view once.
        uint64_t clsListView = r_class("SBIconListView");
        enum { LV_CAP = 64 };
        uint64_t lvs[LV_CAP];
        int nlv = ch_collect_views_in_windows_main(clsListView, lvs, LV_CAP);
        for (int i = 0; i < nlv; i++) {
            if (rc_safe_msg(lvs[i], "isDock", 0, 0, 0, 0))
                touched += rc_refresh_list_view(&ctx, lvs[i], &total);
        }
    }
    rc_resize_ctx_destroy(&ctx);
    ch_logf("[DOCKSCALE] resized %d of %d resizable dock icon view(s)\n", touched, total);
    // 0 of 0 (e.g. a dock holding only folders) is a no-op, not a failure;
    // otherwise every resizable icon must have verifiably resized. The
    // configuration setter must have been dispatched either way.
    return cfgOK && touched == total;
}

// iOS 26: the (now-immutable) AMUIInfographIconListLayout doesn't have a
// layoutConfiguration we can mutate, so we bypass it entirely and just
// adjust the live SBIconListViews and their child SBIconViews directly.
// Effects are one-shot at Run; iOS 26's auto-layout will re-fit on a
// subsequent layout pass (orientation change, page swipe, etc.).
// On iOS 26 the icon GRID is positioned inside each page by the immutable
// AMUIInfographIconListLayout, using static qword tables in AmbientUI's
// __const segment. The SBIconListView itself (the "page" view) is laid
// out by auto-layout to fill the screen, so setFrame: on it has no
// visible effect — the page-internal grid re-centers within whatever
// bounds we set. The reliable iOS 26 lever is per-icon image size via
// -[SBIconView setIconImageInfo:], which DOES still exist and which
// auto-layout respects on the next pass.
//
// To keep the same Settings UI working, we apply a CATransform3D /
// `transform` SCALE to each non-dock list view that incorporates the
// user-set "extra padding" as a scale-down ratio. Effective padding:
// w/h_new = w/h - (left+right) / -(top+bottom). The whole grid shrinks
// inside its bounds, creating visible empty space at the edges. The
// translation is the half-difference of each edge pair, so asymmetric
// requests remain asymmetric instead of being silently recentered. The
// dock gets its own transform driven by dockExL/dockExR.
typedef struct {
    double scaleX;
    double scaleY;
    double tx;
    double ty;
} CHLayout26Transform;

static CHLayout26Transform ds_layout26_transform_for_edges(double width,
                                                           double height,
                                                           double extraLeft,
                                                           double extraRight,
                                                           double extraTop,
                                                           double extraBottom,
                                                           double iconScale)
{
    CHLayout26Transform result = {
        .scaleX = 1.0,
        .scaleY = 1.0,
        .tx = 0.0,
        .ty = 0.0,
    };
    bool widthPaddingValid = false;
    bool heightPaddingValid = false;
    if (extraLeft + extraRight != 0.0 && width > 0.0) {
        double availableWidth = width - (extraLeft + extraRight);
        if (availableWidth > 0.0) {
            result.scaleX = availableWidth / width;
            widthPaddingValid = true;
        }
    }
    if (extraTop + extraBottom != 0.0 && height > 0.0) {
        double availableHeight = height - (extraTop + extraBottom);
        if (availableHeight > 0.0) {
            result.scaleY = availableHeight / height;
            heightPaddingValid = true;
        }
    }
    if (iconScale > 0.0 && iconScale != 1.0) {
        result.scaleX *= iconScale;
        result.scaleY *= iconScale;
    }
    // UIView transforms are centered on the view's anchor point. Scaling
    // therefore contributes equal space on both sides; only the half-
    // difference translation can preserve an asymmetric request.
    if (widthPaddingValid) result.tx = (extraLeft - extraRight) / 2.0;
    if (heightPaddingValid) result.ty = (extraTop - extraBottom) / 2.0;
    return result;
}

// iOS 27: SBIconListView has live setters for both things the sliders ask for,
// so no page transform is needed. The transform below squashes the icons
// whenever the horizontal and vertical padding ratios differ (checked against
// SpringBoardHome in 27.0.1, 24A446):
//   setAdditionalLayoutInsets:  added to the stock insets; the grid is laid
//                               out again inside what is left.
//   setIconContentScale:        one factor for both axes, and the icon spacing
//                               is recomputed for the scaled size.
// Neither touches the icon image caches.
//
// A list view turns scaling on for its icon views only when its layout metrics
// answer YES to -adjustedIconContentScaleToFit, i.e. when SpringBoard shrank
// the grid itself. Otherwise the spacing would change and the icons would stay
// full size. Only the two SBIconListView layout paths read that flag, so force
// it to YES; this also covers icon views created or recycled later. It stays
// in place until a respring: at scale 1.0 it has no visible effect.
static bool ds_layout27_force_icon_scaling(void)
{
    uint64_t cls      = r_class("SBIconListViewLayoutMetrics");
    uint64_t sel      = r_sel("adjustedIconContentScaleToFit");
    uint64_t proxy    = r_class("NSProxy");
    uint64_t object   = r_class("NSObject");
    uint64_t selProxy = r_sel("isProxy");   // NSProxy answers YES, NSObject NO
    if (!r_is_objc_ptr(cls) || !sel || !r_is_objc_ptr(proxy) ||
        !r_is_objc_ptr(object) || !selProxy) {
        ch_logf("[LAYOUT27] icon scaling hook: class/selector unavailable\n");
        return false;
    }
    uint64_t method   = r_dlsym_call(R_TIMEOUT, "class_getInstanceMethod", cls, sel, 0, 0, 0, 0, 0, 0);
    uint64_t yesM     = r_dlsym_call(R_TIMEOUT, "class_getInstanceMethod", proxy, selProxy, 0, 0, 0, 0, 0, 0);
    uint64_t noM      = r_dlsym_call(R_TIMEOUT, "class_getInstanceMethod", object, selProxy, 0, 0, 0, 0, 0, 0);
    uint64_t yesIMP   = yesM ? r_dlsym_call(R_TIMEOUT, "method_getImplementation", yesM, 0, 0, 0, 0, 0, 0, 0) : 0;
    uint64_t noIMP    = noM ? r_dlsym_call(R_TIMEOUT, "method_getImplementation", noM, 0, 0, 0, 0, 0, 0, 0) : 0;
    if (!method || !yesIMP || yesIMP == noIMP) {
        ch_logf("[LAYOUT27] icon scaling hook unavailable (method=0x%llx yesIMP=0x%llx)\n", method, yesIMP);
        return false;
    }
    // Never rewrite a live method table that already holds our IMP.
    if (r_dlsym_call(R_TIMEOUT, "method_getImplementation", method, 0, 0, 0, 0, 0, 0, 0) == yesIMP) return true;
    uint64_t oldIMP = r_dlsym_call(R_TIMEOUT, "method_setImplementation", method, yesIMP, 0, 0, 0, 0, 0, 0);
    ch_logf("[LAYOUT27] icon scaling hook installed oldIMP=0x%llx\n", oldIMP);
    return oldIMP != 0;
}

static bool ds_layout27_apply_list_view(uint64_t lv, const char *what,
                                        const RC_UIEdgeInsets *extra, double iconScale)
{
    if (!r_responds(lv, "setAdditionalLayoutInsets:") ||
        !r_responds(lv, "setIconContentScale:") ||
        !r_responds(lv, "layoutIconsNow")) {
        ch_logf("[LAYOUT27]   %s: list view setters missing; left unchanged\n", what);
        return false;
    }
    // Drop a transform left by an earlier build in this SpringBoard session.
    double identity[6] = { 1.0, 0.0, 0.0, 1.0, 0.0, 0.0 };
    r_msg2_main_raw(lv, "setTransform:", identity, sizeof(identity), NULL, 0, NULL, 0, NULL, 0);
    bool ok = r_last_main_ok();
    r_msg2_main_raw(lv, "setAdditionalLayoutInsets:", extra, sizeof(*extra), NULL, 0, NULL, 0, NULL, 0);
    ok = r_last_main_ok() && ok;
    r_msg2_main_raw(lv, "setIconContentScale:", &iconScale, sizeof(iconScale), NULL, 0, NULL, 0, NULL, 0);
    ok = r_last_main_ok() && ok;
    r_msg2_main(lv, "layoutIconsNow", 0, 0, 0, 0);
    ok = r_last_main_ok() && ok;

    RC_UIEdgeInsets gotInsets = {0};
    double gotScale = 0.0;
    double spacing[2] = { 0.0, 0.0 };
    ok = r_msg2_main_struct_ret(lv, "additionalLayoutInsets", &gotInsets, sizeof(gotInsets),
                                NULL, 0, NULL, 0, NULL, 0, NULL, 0) && ok;
    ok = r_msg2_main_struct_ret(lv, "iconContentScale", &gotScale, sizeof(gotScale),
                                NULL, 0, NULL, 0, NULL, 0, NULL, 0) && ok;
    ok = ok && fabs(gotScale - iconScale) < 0.001 &&
         fabs(gotInsets.top - extra->top) < 0.01 && fabs(gotInsets.left - extra->left) < 0.01 &&
         fabs(gotInsets.bottom - extra->bottom) < 0.01 && fabs(gotInsets.right - extra->right) < 0.01;
    bool haveSpacing = r_responds(lv, "effectiveIconSpacing") &&
        r_msg2_main_struct_ret(lv, "effectiveIconSpacing", spacing, sizeof(spacing),
                               NULL, 0, NULL, 0, NULL, 0, NULL, 0);
    ch_logf("[LAYOUT27]   %s insets=T%.1f/L%.1f/B%.1f/R%.1f iconScale=%.3f spacing=%.1fx%.1f%s%s\n",
           what, gotInsets.top, gotInsets.left, gotInsets.bottom, gotInsets.right, gotScale,
           spacing[0], spacing[1],
           haveSpacing && (spacing[0] < 0.0 || spacing[1] < 0.0)
               ? " (icons overlap: lower the padding or the icon scale)" : "",
           ok ? "" : " (NOT verified)");
    return ok;
}

// ---- iOS 26+: shared layout configurations ----
//
// Every Home Screen page takes its icon size and insets from the layout
// configuration of its icon location, so changing that also covers apps and
// pages added later, until SpringBoard restarts. Checked on a live iOS 26.3
// Home Screen; iOS 27 has the same classes and setters.
//
// Pages with widgets can use a location of their own, with its own
// configuration: both have to change or those pages fall back to stock.

static bool rc_insets_equal(const RC_UIEdgeInsets *a, const RC_UIEdgeInsets *b)
{
    return fabs(a->top - b->top) < 0.01 && fabs(a->left - b->left) < 0.01 &&
           fabs(a->bottom - b->bottom) < 0.01 && fabs(a->right - b->right) < 0.01;
}

static bool rc_insets_from_defaults(NSString *key, RC_UIEdgeInsets *out)
{
    NSArray *a = [[NSUserDefaults standardUserDefaults] arrayForKey:key];
    if (a.count != 4) return false;
    for (id v in a) if (![v isKindOfClass:[NSNumber class]]) return false;
    *out = (RC_UIEdgeInsets){ [a[0] doubleValue], [a[1] doubleValue],
                              [a[2] doubleValue], [a[3] doubleValue] };
    return true;
}

static void rc_insets_to_defaults(NSString *key, const RC_UIEdgeInsets *i)
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setObject:@[ @(i->top), @(i->left), @(i->bottom), @(i->right) ] forKey:key];
    [d synchronize];
}

static bool rc_read_insets(uint64_t cfg, RC_UIEdgeInsets *out)
{
    return r_msg2_main_struct_ret(cfg, "portraitLayoutInsets", out, sizeof(*out),
                                  NULL, 0, NULL, 0, NULL, 0, NULL, 0);
}

static bool rc_read_icon_info(uint64_t cfg, RC_SBIconImageInfo *out)
{
    return r_msg2_main_struct_ret(cfg, "iconImageInfo", out, sizeof(*out),
                                  NULL, 0, NULL, 0, NULL, 0, NULL, 0) &&
           rc_info_plausible(out);
}

// Read the stock icon geometry from the Folder icon location on the main
// thread. Rejects a shared config object (same pointer as excludeCfg) so we
// never mistake an already-scaled Home/Dock config for stock.
static bool rc_read_stock_icon_info_from_folder(uint64_t provider, uint64_t excludeCfg, RC_SBIconImageInfo *out)
{
    if (!out) return false;
    if (!r_is_objc_ptr(provider)) {
        uint64_t ctrlCls = r_class("SBIconController");
        uint64_t ctrl = r_is_objc_ptr(ctrlCls) ? r_msg2(ctrlCls, "sharedInstance", 0, 0, 0, 0) : 0;
        uint64_t mgr = r_is_objc_ptr(ctrl) ? r_msg2(ctrl, "iconManager", 0, 0, 0, 0) : 0;
        provider = r_is_objc_ptr(mgr) ? r_msg2(mgr, "listLayoutProvider", 0, 0, 0, 0) : 0;
    }
    if (!r_is_objc_ptr(provider) || !r_responds(provider, "layoutForIconLocation:")) return false;
    uint64_t loc = r_cfstr("SBIconLocationFolder");
    if (!loc) return false;
    uint64_t layout = r_msg2_main(provider, "layoutForIconLocation:", loc, 0, 0, 0);
    r_release(loc);
    if (!r_last_main_ok() || !r_is_objc_ptr(layout) || !r_responds(layout, "layoutConfiguration")) return false;
    uint64_t cfg = r_msg2_main(layout, "layoutConfiguration", 0, 0, 0, 0);
    if (!r_last_main_ok() || !r_is_objc_ptr(cfg)) return false;
    if (excludeCfg && cfg == excludeCfg) return false;
    return rc_read_icon_info(cfg, out);
}

// Stock insets + extra. As for the icon size, the stock value is remembered
// next to the one we set, so a second run doesn't add the padding twice.
static RC_UIEdgeInsets rc_padded_insets(const RC_UIEdgeInsets *cur, const RC_UIEdgeInsets *extra,
                                        NSString *where)
{
    NSString *nativeKey = [@"LayoutInsetsNative" stringByAppendingString:where];
    NSString *appliedKey = [@"LayoutInsetsApplied" stringByAppendingString:where];
    NSString *prevKey = [@"LayoutInsetsAppliedPrev" stringByAppendingString:where];
    RC_UIEdgeInsets native = {0}, applied = {0}, prev = {0};
    bool haveApplied = rc_insets_from_defaults(appliedKey, &applied);
    bool havePrev = rc_insets_from_defaults(prevKey, &prev);
    bool ours = (haveApplied && rc_insets_equal(cur, &applied)) ||
                (havePrev && rc_insets_equal(cur, &prev));
    if (!ours || !rc_insets_from_defaults(nativeKey, &native)) {
        native = *cur;
        rc_insets_to_defaults(nativeKey, &native);
    }
    RC_UIEdgeInsets out = {
        .top    = native.top + extra->top,
        .left   = native.left + extra->left,
        .bottom = native.bottom + extra->bottom,
        .right  = native.right + extra->right,
    };
    if (haveApplied && !rc_insets_equal(&applied, &out)) rc_insets_to_defaults(prevKey, &applied);
    rc_insets_to_defaults(appliedKey, &out);
    return out;
}

static uint64_t rc_layout_config_for_location(uint64_t provider, const char *location)
{
    uint64_t loc = r_cfstr(location);
    if (!loc) return 0;
    uint64_t layout = r_msg2_main(provider, "layoutForIconLocation:", loc, 0, 0, 0);
    r_release(loc);
    if (!r_last_main_ok() || !r_responds(layout, "layoutConfiguration")) return 0;
    uint64_t cfg = r_msg2_main(layout, "layoutConfiguration", 0, 0, 0, 0);
    return r_last_main_ok() && r_responds(cfg, "setIconImageInfo:") &&
           r_responds(cfg, "setPortraitLayoutInsets:") ? cfg : 0;
}

// Drop the per-page adjustments of the fallback path (or of an older Cyanide
// in the same SpringBoard session), so they don't add to the shared ones.
static bool ds_layout26_clear_page_overrides(uint64_t lv)
{
    double identity[6] = { 1.0, 0.0, 0.0, 1.0, 0.0, 0.0 };
    r_msg2_main_raw(lv, "setTransform:", identity, sizeof(identity), NULL, 0, NULL, 0, NULL, 0);
    bool ok = r_last_main_ok();
    if (ds_layout_ios_major() < 27) return ok;   // only the iOS 27 fallback sets these
    RC_UIEdgeInsets none = {0};
    double one = 1.0;
    r_msg2_main_raw(lv, "setAdditionalLayoutInsets:", &none, sizeof(none), NULL, 0, NULL, 0, NULL, 0);
    ok = r_last_main_ok() && ok;
    r_msg2_main_raw(lv, "setIconContentScale:", &one, sizeof(one), NULL, 0, NULL, 0, NULL, 0);
    return r_last_main_ok() && ok;
}

// SpringBoard looks icon images up by their exact size, and preloads them for
// the size its icon image cache was created with. After a resize that cache is
// still the old size, so nothing is ready and icons are drawn while swiping.
// Do what -[SBHIconManager setListLayoutProvider:animated:] does when the size
// changes: drop the cache, let the getter build one from the current layout,
// and hand it to the root folder. Best effort: icons still load without it.
// Returns true when a new cache is in place and should be preloaded.
static bool ds_layout26_renew_icon_cache(uint64_t mgr, const RC_SBIconImageInfo *want)
{
    if (!r_responds(mgr, "iconImageCache") || !r_responds(mgr, "_precacheDataForRootIcons") ||
        !r_responds(mgr, "rootFolderController")) {
        ch_logf("[LAYOUT26] icon cache: selectors missing, not renewed\n");
        return false;
    }
    uint64_t cache = r_msg2_main(mgr, "iconImageCache", 0, 0, 0, 0);
    RC_SBIconImageInfo have = {0};
    if (!r_last_main_ok() || !r_responds(cache, "iconImageInfo") || !rc_read_icon_info(cache, &have)) {
        ch_logf("[LAYOUT26] icon cache: size not readable, not renewed\n");
        return false;
    }
    if (rc_info_equal(&have, want)) return false;   // already this size
    uint64_t root = r_msg2_main(mgr, "rootFolderController", 0, 0, 0, 0);
    if (!r_last_main_ok() || !r_responds(root, "setIconImageCache:")) return false;

    // Key-value coding clears the field on the main thread with the right
    // retain/release. It raises for an unknown key, so check the field first.
    uint64_t cls = r_dlsym_call(R_TIMEOUT, "object_getClass", mgr, 0, 0, 0, 0, 0, 0, 0);
    uint64_t name = cls ? r_alloc_str("_iconImageCache") : 0;
    uint64_t ivar = name ? r_dlsym_call(R_TIMEOUT, "class_getInstanceVariable",
                                        cls, name, 0, 0, 0, 0, 0, 0) : 0;
    if (name) r_free(name);
    uint64_t key = ivar ? r_cfstr("iconImageCache") : 0;
    if (!key) {
        ch_logf("[LAYOUT26] icon cache: field missing, not renewed\n");
        return false;
    }
    r_msg2_main(mgr, "setValue:forKey:", 0, key, 0, 0);
    r_release(key);

    RC_SBIconImageInfo got = {0};
    cache = r_msg2_main(mgr, "iconImageCache", 0, 0, 0, 0);
    if (!r_last_main_ok() || !r_responds(cache, "iconImageInfo") ||
        !rc_read_icon_info(cache, &got) || !rc_info_equal(&got, want)) {
        ch_logf("[LAYOUT26] icon cache: still %.1f pt (NOT verified)\n", got.width);
        return false;
    }
    r_msg2_main(root, "setIconImageCache:", cache, 0, 0, 0);
    bool ok = r_last_main_ok();
    ch_logf("[LAYOUT26] icon cache: %.1f -> %.1f pt%s\n", have.width, got.width,
           ok ? "" : " (root folder not updated)");
    return true;
}

// Returns false with *unavailable = true when nothing was changed and the
// caller should use the per-page fallback.
static bool ds_layout26_apply_shared(uint64_t ctrl, uint64_t mgr,
                                     const RC_UIEdgeInsets *homeExtra, const RC_UIEdgeInsets *dockExtra,
                                     double homeScale, double dockScale, bool *unavailable)
{
    *unavailable = true;
    uint64_t provider = rc_list_layout_provider(ctrl, mgr);
    uint64_t dockLV = rc_dock_list_view(ctrl, mgr);
    if (!r_responds(provider, "layoutForIconLocation:")) {
        ch_logf("[LAYOUT26] no Home Screen layout provider\n");
        return false;
    }

    struct { const char *location; NSString *where; bool dock; uint64_t cfg;
             RC_SBIconImageInfo info; RC_UIEdgeInsets insets; } t[] = {
        { "SBIconLocationRoot",            @"Home",        false },
        { "SBIconLocationRootWithWidgets", @"HomeWidgets", false },
        { "SBIconLocationDock",            @"Dock",        true  },
    };
    enum { N = sizeof(t) / sizeof(t[0]) };
    // Read everything first: nothing is touched unless all of it is readable.
    for (int i = 0; i < N; i++) {
        t[i].cfg = rc_layout_config_for_location(provider, t[i].location);
        if (!t[i].cfg && i == 1) continue;   // no separate widget layout: fine
        if (!t[i].cfg || !rc_read_icon_info(t[i].cfg, &t[i].info) ||
            !rc_read_insets(t[i].cfg, &t[i].insets)) {
            ch_logf("[LAYOUT26] %s: shared layout configuration not usable\n", t[i].location);
            return false;
        }
        if (i == 1 && t[1].cfg == t[0].cfg) t[1].cfg = 0;   // same object: set it once
    }

    enum { LV_CAP = 64 };
    uint64_t lvs[LV_CAP];
    int nlv = rc_root_page_list_views(mgr, lvs, LV_CAP - 1);
    if (nlv == 0) { ch_logf("[LAYOUT26] no live pages found\n"); return false; }
    if (dockLV) lvs[nlv++] = dockLV;
    if (!r_responds(lvs[0], "removeAllIconViews") || !r_responds(lvs[0], "layoutIconsNow")) {
        ch_logf("[LAYOUT26] list views can't be rebuilt\n");
        return false;
    }

    RC_SBIconImageInfo cacheInfo = {0};
    bool haveCacheInfo = false;
    if (r_responds(mgr, "iconImageCache")) {
        uint64_t cache = r_msg2_main(mgr, "iconImageCache", 0, 0, 0, 0);
        if (r_last_main_ok() && r_is_objc_ptr(cache) && r_responds(cache, "iconImageInfo")) {
            haveCacheInfo = rc_read_icon_info(cache, &cacheInfo);
        }
    }

    *unavailable = false;
    bool ok = true;
    bool anyChanged = false;
    for (int i = 0; i < N; i++) {
        if (!t[i].cfg) continue;
        RC_SBIconImageInfo info = rc_scaled_icon_info_for_location(
            provider, t[i].cfg, t[i].location, t[i].dock ? dockScale : homeScale,
            t[i].where, "LAYOUT26", &cacheInfo, haveCacheInfo);
        RC_UIEdgeInsets insets = rc_padded_insets(&t[i].insets, t[i].dock ? dockExtra : homeExtra,
                                                  t[i].where);
        // Identity scale / zero padding on a stock layout must not tear down
        // and rebuild every Home page. Only touch and rebuild when a value
        // actually differs from what SpringBoard already has.
        if (rc_info_equal(&t[i].info, &info) && rc_insets_equal(&t[i].insets, &insets)) {
            ch_logf("[LAYOUT26] %s unchanged icon=%.1f insets=T%.1f/L%.1f/B%.1f/R%.1f\n",
                   t[i].location, info.width, insets.top, insets.left, insets.bottom, insets.right);
            continue;
        }
        anyChanged = true;
        rc_set_icon_info_on(t[i].cfg, 0, &info, /*async=*/false);
        rc_set_insets_on(t[i].cfg, 0, &insets);
        // The read-back decides, not the setters' replies.
        RC_SBIconImageInfo gotInfo = {0};
        RC_UIEdgeInsets gotInsets = {0};
        bool set = rc_read_icon_info(t[i].cfg, &gotInfo) && rc_info_equal(&gotInfo, &info) &&
                   rc_read_insets(t[i].cfg, &gotInsets) && rc_insets_equal(&gotInsets, &insets);
        ch_logf("[LAYOUT26] %s icon=%.1f insets=T%.1f/L%.1f/B%.1f/R%.1f%s\n", t[i].location,
               gotInfo.width, gotInsets.top, gotInsets.left, gotInsets.bottom, gotInsets.right,
               set ? "" : " (NOT verified)");
        ok = set && ok;
    }

    // Before the rebuild, so the new icon views get the new cache.
    RC_SBIconImageInfo homeInfo = {0};
    bool preload = rc_read_icon_info(t[0].cfg, &homeInfo) &&
                   ds_layout26_renew_icon_cache(mgr, &homeInfo);
    if (!anyChanged && !preload) {
        ch_logf("[LAYOUT26] shared layout already at requested values; skipping rebuild\n");
        return ok;
    }

    // Icon views keep the size they were built with. Let each page build new
    // ones; resizing the old ones in place left blank dock icons on iOS 26.
    for (int i = 0; i < nlv; i++) {
        ok = ds_layout26_clear_page_overrides(lvs[i]) && ok;
        r_msg2_main(lvs[i], "removeAllIconViews", 0, 0, 0, 0);
        ok = r_last_main_ok() && ok;
        r_msg2_main(lvs[i], "layoutIconsNow", 0, 0, 0, 0);
        ok = r_last_main_ok() && ok;
        rc_report_progress(i + 1, nlv, i + 1, nlv);
    }
    if (preload) {
        // Runs in the background, nearest pages first, as after a respring.
        r_msg2_main(mgr, "_precacheDataForRootIcons", 0, 0, 0, 0);
        ch_logf("[LAYOUT26] icon preload %s\n", r_last_main_ok() ? "started" : "not confirmed");
    }
    ch_logf("[LAYOUT26] shared layout applied, %d list view(s) rebuilt ok=%d\n", nlv, ok);
    return ok;
}

static bool ch_layout_apply_in_session_ios26(double exL, double exR, double exT, double exB,
                                             double dockExL, double dockExR,
                                             double homeScale, double dockScale)
{
    ch_logf("[LAYOUT26] home=+L%.1f/R%.1f/T%.1f/B%.1f dock=+L%.1f/R%.1f homeScale=%.2f dockScale=%.2f\n",
           exL, exR, exT, exB, dockExL, dockExR, homeScale, dockScale);

    uint64_t clsListView = r_class("SBIconListView");
    if (!clsListView) { ch_logf("[LAYOUT26] SBIconListView class missing\n"); return false; }

    // Resolve dock list view up front so we can identify it by pointer
    // instead of relying on -[SBIconListView isDock] (which returns NO
    // for everything we tried on iOS 26.0.1).
    uint64_t ctrl = rc_icon_controller();
    uint64_t mgr  = rc_icon_manager_for(ctrl);
    uint64_t dockLV = rc_dock_list_view(ctrl, mgr);
    if (dockLV) ch_logf("[LAYOUT26] dockListView=0x%llx\n", dockLV);

    RC_UIEdgeInsets homeExtra = { .top = exT, .left = exL, .bottom = exB, .right = exR };
    RC_UIEdgeInsets dockExtra = { .top = 0.0, .left = dockExL, .bottom = 0.0, .right = dockExR };
    bool unavailable = false;
    bool sharedOK = ds_layout26_apply_shared(ctrl, mgr, &homeExtra, &dockExtra,
                                             homeScale, dockScale, &unavailable);
    if (!unavailable) return sharedOK;
    ch_logf("[LAYOUT26] falling back to per-page adjustments; new pages stay stock\n");

    enum { LV_CAP = 64 };
    uint64_t lvs[LV_CAP];
    int nlv = rc_collect_home_list_views(mgr, lvs, LV_CAP - 1, "LAYOUT26");
    // The direct path returns only the pages; the dock is transformed too.
    bool haveDock = false;
    for (int i = 0; i < nlv; i++) if (lvs[i] == dockLV) haveDock = true;
    if (dockLV && !haveDock) lvs[nlv++] = dockLV;
    ch_logf("[LAYOUT26] discovered %d SBIconListView(s)\n", nlv);
    if (nlv == 0) return false;

    bool anyOk = false;
    bool ios27 = ds_layout_ios_major() >= 27;
    bool allOk27 = true;
    if (ios27 && (homeScale != 1.0 || dockScale != 1.0)) allOk27 = ds_layout27_force_icon_scaling();

    // Establish the "canonical" home page size — the most common (w,h) among
    // the collected SBIconListViews. Everything that matches this size is
    // treated as a home page; everything else (App Library, Today view,
    // nested grids) is skipped so we don't fight their auto-layout and make
    // icons "disappear".
    int sizeCounts[LV_CAP] = {0};
    double sizeW[LV_CAP] = {0}, sizeH[LV_CAP] = {0};
    int distinctSizes = 0;
    double frameCache[LV_CAP][4];
    bool haveFrameCache[LV_CAP];
    for (int i = 0; i < nlv; i++) {
        haveFrameCache[i] = false;
        if (!lvs[i]) continue;
        // -bounds, not -frame: frame reflects the transform a prior Run
        // applied below, which would skew both the size vote and the scale.
        haveFrameCache[i] = r_msg2_main_struct_ret(lvs[i], "bounds",
                                                    frameCache[i], sizeof(frameCache[i]),
                                                    NULL, 0, NULL, 0, NULL, 0, NULL, 0);
        if (!haveFrameCache[i]) continue;
        double w = frameCache[i][2], h = frameCache[i][3];
        if (lvs[i] == dockLV) continue;     // dock is its own thing
        int found = -1;
        for (int j = 0; j < distinctSizes; j++) {
            if (sizeW[j] == w && sizeH[j] == h) { found = j; break; }
        }
        if (found >= 0) sizeCounts[found]++;
        else if (distinctSizes < LV_CAP) {
            sizeW[distinctSizes] = w;
            sizeH[distinctSizes] = h;
            sizeCounts[distinctSizes] = 1;
            distinctSizes++;
        }
    }
    int bestIdx = -1;
    for (int j = 0; j < distinctSizes; j++) {
        if (bestIdx < 0 || sizeCounts[j] > sizeCounts[bestIdx]) bestIdx = j;
    }
    double homeW = (bestIdx >= 0) ? sizeW[bestIdx] : 0.0;
    double homeH = (bestIdx >= 0) ? sizeH[bestIdx] : 0.0;
    if (bestIdx >= 0) {
        ch_logf("[LAYOUT26] home page size: %.1fx%.1f (matches %d list view(s))\n",
               homeW, homeH, sizeCounts[bestIdx]);
    }

    for (int i = 0; i < nlv; i++) {
        uint64_t lv = lvs[i];
        if (!lv) continue;
        bool isDock = (dockLV != 0 && lv == dockLV);
        if (!isDock) {
            isDock = rc_safe_msg(lv, "isDock", 0, 0, 0, 0) != 0;
        }

        // Skip list views that aren't either the dock or a canonical home
        // page — those are the App Library / Today / nested containers, and
        // transforming them is what was making icons "disappear" earlier.
        if (!isDock && haveFrameCache[i] && bestIdx >= 0) {
            double w = frameCache[i][2], h = frameCache[i][3];
            if (w != homeW || h != homeH) {
                ch_logf("[LAYOUT26]   skip non-page list view {%.1fx%.1f}\n", w, h);
                continue;
            }
        }

        if (ios27) {
            RC_UIEdgeInsets extra = isDock
                ? (RC_UIEdgeInsets){ .top = 0.0, .left = dockExL, .bottom = 0.0, .right = dockExR }
                : (RC_UIEdgeInsets){ .top = exT, .left = exL, .bottom = exB, .right = exR };
            bool ok = ds_layout27_apply_list_view(lv, isDock ? "dock" : "home", &extra,
                                                  isDock ? dockScale : homeScale);
            anyOk |= ok;
            allOk27 &= ok;
            continue;
        }

        // ---- Page-internal grid scale (visible "spacing" + "scale") ----
        // On iOS 26 we drive BOTH the spacing sliders and the scale sliders
        // through one CGAffineTransform per list view. Why not also call
        // -[SBIconView setIconImageInfo:] like the iOS 18 path? Because on
        // iOS 26 that invalidates the icon's cached image and the dock
        // never gets a follow-up layout pass to refetch it, so dock icons
        // stay blank until next respring. Pure transform avoids the cache
        // invalidation entirely — icons just get drawn smaller.
        double frame[4] = { 0, 0, 0, 0 };
        bool haveFrame = haveFrameCache[i];
        if (haveFrame) memcpy(frame, frameCache[i], sizeof(frame));
        else haveFrame = r_msg2_main_struct_ret(lv, "bounds", frame, sizeof(frame),
                                                NULL, 0, NULL, 0, NULL, 0, NULL, 0);
        if (haveFrame) {
            double w = frame[2], h = frame[3];
            if (isDock) {
                // Dock keeps its historical uniform scaleY=scaleX behavior:
                // feed the horizontal total into two equal vertical edges so
                // the shared helper does not turn a horizontal pad into a
                // vertical stretch. Equal synthetic edges also keep ty at 0.
                double dockTotal = dockExL + dockExR;
                CHLayout26Transform transform = ds_layout26_transform_for_edges(
                    w, w, dockExL, dockExR,
                    dockTotal / 2.0, dockTotal / 2.0,
                    dockScale);
                double scaleX = transform.scaleX;
                double scaleY = transform.scaleY;
                double tx = transform.tx;
                double ty = transform.ty;
                if (scaleX != 1.0 || scaleY != 1.0 || tx != 0.0 || ty != 0.0) {
                    // CGAffineTransform: { a, b, c, d, tx, ty } — 6 doubles, 48 bytes.
                    double xf[6] = { scaleX, 0.0, 0.0, scaleY, tx, ty };
                    r_msg2_main_raw(lv, "setTransform:",
                                    xf, sizeof(xf),
                                    NULL, 0, NULL, 0, NULL, 0);
                    bool setOk = r_last_main_ok();
                    ch_logf("[LAYOUT26]   dock transform scale=(%.3f,%.3f) tx=%.1f ty=%.1f frameWxH=%.1fx%.1f%s\n",
                           scaleX, scaleY, tx, ty, w, h,
                           setOk ? "" : " (setTransform: failed)");
                    if (setOk) anyOk = true;
                } else {
                    // Reset to identity in case a prior Run left a transform.
                    double identity[6] = { 1.0, 0.0, 0.0, 1.0, 0.0, 0.0 };
                    r_msg2_main_raw(lv, "setTransform:",
                                    identity, sizeof(identity),
                                    NULL, 0, NULL, 0, NULL, 0);
                    if (r_last_main_ok()) anyOk = true;
                }
                continue;
            } else {
                CHLayout26Transform transform = ds_layout26_transform_for_edges(w, h,
                                                                                  exL, exR,
                                                                                  exT, exB,
                                                                                  homeScale);
                double scaleX = transform.scaleX;
                double scaleY = transform.scaleY;
                double tx = transform.tx;
                double ty = transform.ty;
                if (scaleX != 1.0 || scaleY != 1.0 || tx != 0.0 || ty != 0.0) {
                    // CGAffineTransform: { a, b, c, d, tx, ty } — 6 doubles, 48 bytes.
                    // Scale plus the edge-difference translation for asymmetric
                    // Home padding. Both axes are composed in one transform so
                    // icon scaling cannot discard the requested offset.
                    double xf[6] = { scaleX, 0.0, 0.0, scaleY, tx, ty };
                    r_msg2_main_raw(lv, "setTransform:",
                                    xf, sizeof(xf),
                                    NULL, 0, NULL, 0, NULL, 0);
                    bool setOk = r_last_main_ok();
                    ch_logf("[LAYOUT26]   home transform scale=(%.3f,%.3f) tx=%.1f ty=%.1f frameWxH=%.1fx%.1f%s\n",
                           scaleX, scaleY, tx, ty, w, h,
                           setOk ? "" : " (setTransform: failed)");
                    if (setOk) anyOk = true;
                } else {
                    // Reset to identity in case a prior Run left a transform.
                    double identity[6] = { 1.0, 0.0, 0.0, 1.0, 0.0, 0.0 };
                    r_msg2_main_raw(lv, "setTransform:",
                                    identity, sizeof(identity),
                                    NULL, 0, NULL, 0, NULL, 0);
                    if (r_last_main_ok()) anyOk = true;
                }
            }
        }
    }
    return ios27 ? (anyOk && allOk27) : anyOk;
}

bool ch_layout_apply_in_session(double exL, double exR, double exT, double exB,
                                       double dockExL, double dockExR,
                                       double homeScale, double dockScale)
{
    if (ds_layout_ios_major() >= 26) {
        return ch_layout_apply_in_session_ios26(exL, exR, exT, exB,
                                                        dockExL, dockExR, homeScale, dockScale);
    }
    bool homeOK = rc_home_spacing(exL, exR, exT, exB, false);
    bool dockOK = rc_dock_spacing(dockExL, dockExR, false);
    if (homeOK || dockOK) {
        uint64_t mgr = rc_icon_manager_for(rc_icon_controller());
        rc_force_manager_relayout(mgr, r_class("NSInvocation"));
    }
    bool ok = homeOK && dockOK;
    if (homeScale > 0.0) ok &= ch_layout_home_scale_in_session(homeScale);
    if (dockScale > 0.0) ok &= ch_layout_dock_scale_in_session(dockScale);
    return ok;
}

bool ch_layout_restore_in_session(void)
{
    // The pre-iOS-26 path restores the documented native insets (60/27/100/27
    // and 16/16) and uses the native icon-image records captured before the
    // first scale apply. The iOS-26 path receives zero extras and unit scales,
    // which deliberately emits identity transforms without touching icon
    // image caches. Saved slider values remain in NSUserDefaults for a later
    // re-enable; only the caller's applied-state marker is cleared.
    return ch_layout_apply_in_session(0.0, 0.0, 0.0, 0.0,
                                             0.0, 0.0, 1.0, 1.0);
}
