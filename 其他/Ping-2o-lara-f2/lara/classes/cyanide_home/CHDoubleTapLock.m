//
//  CHDoubleTapLock.m
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//

#import "CHome.h"
#import "CHInternal.h"
#import <Foundation/Foundation.h>
#import <stdio.h>
#import <string.h>
#import <unistd.h>
#import <errno.h>
#import <signal.h>
#import <stdlib.h>
#import <sys/sysctl.h>
#import <sys/time.h>
// outcome codes returned by ch_install_double_tap_on_view so callers can
// summarise per-iteration results without each call printing its own line.
typedef enum { DTLockOutcomeFailed = 0, DTLockOutcomeInstalled, DTLockOutcomeAlreadyInstalled } DTLockOutcome;

typedef struct {
    double x;
    double y;
    double width;
    double height;
} DSTCGRect;

static bool ch_object_class_name(uint64_t obj, char *out, size_t outLen)
{
    if (!r_is_objc_ptr(obj) || !out || outLen < 2) return false;
    out[0] = '\0';

    uint64_t remoteName = r_dlsym_call(R_TIMEOUT, "object_getClassName",
                                       obj, 0, 0, 0, 0, 0, 0, 0);
    if (!remoteName) return false;
    uint64_t copy = r_dlsym_call(R_TIMEOUT, "strdup",
                                 remoteName, 0, 0, 0, 0, 0, 0, 0);
    if (!copy) return false;
    bool readOK = ch_remote_read(copy, out, outLen - 1);
    out[outLen - 1] = '\0';
    r_free(copy);
    return readOK && out[0] != '\0';
}

static bool ch_set_view_frame_to_bounds(uint64_t view, uint64_t parent)
{
    DSTCGRect bounds = {0};
    if (!r_msg2_main_struct_ret(parent, "bounds", &bounds, sizeof(bounds),
                                NULL, 0, NULL, 0, NULL, 0, NULL, 0)) {
        return false;
    }
    r_msg2_main_raw(view, "setFrame:",
                    &bounds, sizeof(bounds),
                    NULL, 0, NULL, 0, NULL, 0);
    // -setFrame: returns void: only the dispatch status says it ran.
    return r_last_main_ok();
}

// After a main-thread call whose completion is unknown: is gr attached to
// view? 1 yes, 0 no, -1 can't tell.
static int ch_view_has_recognizer(uint64_t view, uint64_t gr)
{
    uint64_t list = r_msg2_main_retained(view, "gestureRecognizers");
    if (!list) return r_last_main_ok() ? 0 : -1;   // nil array: none attached
    uint64_t has = r_msg2(list, "containsObject:", gr, 0, 0, 0);
    bool ok = r_last_call_ok();
    r_release(list);
    return ok ? (has & 0xff ? 1 : 0) : -1;
}

// Is view a subview of parent? Same convention.
static int ch_view_in_parent(uint64_t view, uint64_t parent)
{
    uint64_t superview = r_msg2_main(view, "superview", 0, 0, 0, 0);
    if (!r_last_main_ok()) return -1;
    return superview == parent ? 1 : 0;
}

// Failed installs below leave their unattached recognizer / catcher alive
// on purpose: releasing it would deallocate a UIKit object, and no release
// path here is sure to do that on SpringBoard's main thread (the cached
// main-thread invocation keeps its own retain of the target until it is
// retargeted from the RemoteCall thread). A rare failure leaks one object.

static DTLockOutcome ch_install_double_tap_on_view(uint64_t view, uint64_t sb, uint64_t selLock, uint64_t assocKey, const char *tag, bool verbose)
{
    if (!r_is_objc_ptr(view) || !r_is_objc_ptr(sb) || !selLock || !assocKey) return DTLockOutcomeFailed;

    uint64_t existing = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject",
                                     view, assocKey, 0, 0, 0, 0, 0, 0);
    if (r_is_objc_ptr(existing)) {
        if (verbose) ch_logf("[DST:LOCK] %s already installed\n", tag);
        return DTLockOutcomeAlreadyInstalled;
    }

    uint64_t clsGR = r_class("UITapGestureRecognizer");
    uint64_t gr = r_is_objc_ptr(clsGR) ? r_msg2(clsGR, "alloc", 0, 0, 0, 0) : 0;
    gr = r_is_objc_ptr(gr) ? r_msg2(gr, "initWithTarget:action:", sb, selLock, 0, 0) : 0;
    if (!r_is_objc_ptr(gr)) {
        ch_logf("[DST:LOCK] %s recognizer allocation failed\n", tag);
        return DTLockOutcomeFailed;
    }

    r_msg2(gr, "setNumberOfTapsRequired:", 2, 0, 0, 0);
    if (r_responds(gr, "setCancelsTouchesInView:"))
        r_msg2(gr, "setCancelsTouchesInView:", 0, 0, 0, 0);
    if (r_responds(gr, "setDelaysTouchesBegan:"))
        r_msg2(gr, "setDelaysTouchesBegan:", 0, 0, 0, 0);

    r_msg2_main(view, "addGestureRecognizer:", gr, 0, 0, 0);
    if (!r_last_main_ok()) {
        // It may or may not have run: look before recording anything, so a
        // retry neither misses the install nor adds a second recognizer.
        int attached = ch_view_has_recognizer(view, gr);
        if (attached == 0) {
            ch_logf("[DST:LOCK] %s addGestureRecognizer: did not run\n", tag);
            return DTLockOutcomeFailed;
        }
        if (attached < 0) {
            // Can't tell: leave gr (it may be attached) and record nothing;
            // the next apply looks again.
            ch_logf("[DST:LOCK] %s addGestureRecognizer: outcome unknown\n", tag);
            return DTLockOutcomeFailed;
        }
    }
    r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject",
                 view, assocKey, gr, 1, 0, 0, 0, 0);
    r_release(gr);   // the view and the association hold it now
    if (verbose) ch_logf("[DST:LOCK] installed on %s view=0x%llx\n", tag, view);
    return DTLockOutcomeInstalled;
}

// Install a transparent, backmost hit target. Interactive children remain
// above it, so icon and dock controls do not deliver their touches through
// this recognizer.
static DTLockOutcome ch_install_double_tap_catcher(uint64_t parent,
                                                   uint64_t sb,
                                                   uint64_t selLock,
                                                   uint64_t catcherAssocKey,
                                                   uint64_t gestureAssocKey,
                                                   const char *tag,
                                                   bool verbose)
{
    if (!r_is_objc_ptr(parent) || !catcherAssocKey) return DTLockOutcomeFailed;

    uint64_t existing = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject",
                                     parent, catcherAssocKey, 0, 0, 0, 0, 0, 0);
    if (r_is_objc_ptr(existing)) {
        uint64_t superview = r_msg2_main(existing, "superview", 0, 0, 0, 0);
        if (superview != parent) {
            ch_set_view_frame_to_bounds(existing, parent);
            r_msg2_main(parent, "insertSubview:atIndex:", existing, 0, 0, 0);
            if (!r_last_main_ok() && ch_view_in_parent(existing, parent) != 1) {
                ch_logf("[DST:LOCK] %s catcher reattach not confirmed\n", tag);
                return DTLockOutcomeFailed;
            }
            if (verbose) ch_logf("[DST:LOCK] %s catcher reattached\n", tag);
            return DTLockOutcomeInstalled;
        }
        if (verbose) ch_logf("[DST:LOCK] %s catcher already installed\n", tag);
        return DTLockOutcomeAlreadyInstalled;
    }

    uint64_t UIView = r_class("UIView");
    uint64_t catcher = r_is_objc_ptr(UIView) ? r_msg2_main(UIView, "alloc", 0, 0, 0, 0) : 0;
    catcher = r_is_objc_ptr(catcher) ? r_msg2_main(catcher, "init", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(catcher) || !ch_set_view_frame_to_bounds(catcher, parent)) {
        ch_logf("[DST:LOCK] %s catcher allocation/frame failed\n", tag);
        return DTLockOutcomeFailed;
    }

    r_msg2_main(catcher, "setAutoresizingMask:", (1u << 1) | (1u << 4), 0, 0, 0);
    r_msg2_main(catcher, "setUserInteractionEnabled:", 1, 0, 0, 0);
    r_msg2_main(parent, "insertSubview:atIndex:", catcher, 0, 0, 0);
    if (!r_last_main_ok()) {
        int inParent = ch_view_in_parent(catcher, parent);
        if (inParent != 1) {
            ch_logf("[DST:LOCK] %s catcher insert %s\n", tag,
                   inParent == 0 ? "did not run" : "not confirmed");
            if (inParent < 0) r_msg2_main(catcher, "removeFromSuperview", 0, 0, 0, 0);
            return DTLockOutcomeFailed;
        }
    }

    DTLockOutcome outcome = ch_install_double_tap_on_view(catcher, sb, selLock,
                                                          gestureAssocKey, tag, verbose);
    if (outcome == DTLockOutcomeFailed) {
        r_msg2_main(catcher, "removeFromSuperview", 0, 0, 0, 0);
        return outcome;
    }

    r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject",
                 parent, catcherAssocKey, catcher, 1, 0, 0, 0, 0);
    r_release(catcher);   // the parent and the association hold it now
    return outcome;
}

static bool ch_install_home_page_catcher(uint64_t list,
                                         uint64_t sb,
                                         uint64_t selLock,
                                         uint64_t catcherAssocKey,
                                         uint64_t gestureAssocKey)
{
    if (!r_is_objc_ptr(list)) return false;
    char cls[96] = {0};
    ch_object_class_name(list, cls, sizeof(cls));
    if (!strstr(cls, "IconListView") || strstr(cls, "Dock")) return false;
    if (r_responds(list, "isDock") &&
        r_msg2(list, "isDock", 0, 0, 0, 0)) return false;

    return ch_install_double_tap_catcher(
        list, sb, selLock, catcherAssocKey, gestureAssocKey,
        cls[0] ? cls : "home page", true) != DTLockOutcomeFailed;
}

static int ch_install_home_page_catchers(uint64_t rootFC,
                                         uint64_t sb,
                                         uint64_t selLock,
                                         uint64_t catcherAssocKey,
                                         uint64_t gestureAssocKey)
{
    if (!r_is_objc_ptr(rootFC)) return 0;
    int installed = 0;

    // Prefer the indexed accessor: visibleIconListViews may contain only the
    // currently displayed page, which would leave every other Home Screen
    // page without an empty-area catcher.
    if (r_responds(rootFC, "iconListViewCount") &&
        r_responds(rootFC, "iconListViewAtIndex:")) {
        uint64_t count = r_msg2_main(rootFC, "iconListViewCount", 0, 0, 0, 0);
        if (count > 32) count = 32;
        for (uint64_t i = 0; i < count; i++) {
            uint64_t list = r_msg2_main(rootFC, "iconListViewAtIndex:", i, 0, 0, 0);
            if (ch_install_home_page_catcher(list, sb, selLock,
                                             catcherAssocKey, gestureAssocKey)) {
                installed++;
            }
        }
        if (installed > 0) return installed;
    }

    const char *arraySelectors[] = { "visibleIconListViews", "iconListViews", NULL };
    for (int s = 0; arraySelectors[s]; s++) {
        if (!r_responds(rootFC, arraySelectors[s])) continue;
        uint64_t lists = r_msg2_main(rootFC, arraySelectors[s], 0, 0, 0, 0);
        uint64_t count = r_is_objc_ptr(lists) ?
            r_msg2_main(lists, "count", 0, 0, 0, 0) : 0;
        if (count > 32) count = 32;
        for (uint64_t i = 0; i < count; i++) {
            uint64_t list = r_msg2_main(lists, "objectAtIndex:", i, 0, 0, 0);
            if (ch_install_home_page_catcher(list, sb, selLock,
                                             catcherAssocKey, gestureAssocKey)) {
                installed++;
            }
        }
        if (installed > 0) return installed;
    }

    const char *currentSelectors[] = {
        "currentIconListView",
        "currentRootIconListView",
        "currentIconList",
        "currentRootIconList",
        NULL,
    };
    for (int s = 0; currentSelectors[s]; s++) {
        if (!r_responds(rootFC, currentSelectors[s])) continue;
        uint64_t list = r_msg2_main(rootFC, currentSelectors[s], 0, 0, 0, 0);
        if (ch_install_home_page_catcher(list, sb, selLock,
                                         catcherAssocKey, gestureAssocKey)) {
            installed++;
            break;
        }
    }
    return installed;
}

static bool ch_class_name_contains(uint64_t obj, const char *needle)
{
    char cls[96] = {0};
    return ch_object_class_name(obj, cls, sizeof(cls)) &&
           strstr(cls, needle) != NULL;
}

static uint64_t ch_cover_sheet_from_controller_array(uint64_t controllers)
{
    uint64_t count = r_is_objc_ptr(controllers) ?
        r_msg2_main(controllers, "count", 0, 0, 0, 0) : 0;
    if (count > 32) count = 32;
    for (uint64_t i = 0; i < count; i++) {
        uint64_t child = r_msg2_main(controllers, "objectAtIndex:", i, 0, 0, 0);
        if (r_is_objc_ptr(child) &&
            ch_class_name_contains(child, "CSCoverSheetViewController")) {
            return child;
        }
    }
    return 0;
}

static uint64_t ch_resolve_cover_sheet_controller(uint64_t root)
{
    uint64_t coverSheet = r_responds(root, "coverSheetViewController") ?
        r_msg2_main(root, "coverSheetViewController", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(coverSheet)) return coverSheet;

    coverSheet = r_ivar_value(root, "_coverSheetViewController");
    if (r_is_objc_ptr(coverSheet)) return coverSheet;

    const char *arraySelectors[] = { "childViewControllers", "viewControllers", NULL };
    for (int s = 0; arraySelectors[s]; s++) {
        if (!r_responds(root, arraySelectors[s])) continue;
        uint64_t controllers = r_msg2_main(root, arraySelectors[s], 0, 0, 0, 0);
        coverSheet = ch_cover_sheet_from_controller_array(controllers);
        if (r_is_objc_ptr(coverSheet)) return coverSheet;
    }
    return 0;
}

static uint64_t ch_cover_sheet_main_page_view(uint64_t window)
{
    uint64_t root = r_is_objc_ptr(window) ?
        r_msg2_main(window, "rootViewController", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(root)) return 0;
    char cls[96] = {0};
    ch_object_class_name(root, cls, sizeof(cls));
    ch_logf("[DST:LOCK] cover sheet root=%s 0x%llx\n",
           cls[0] ? cls : "unknown", root);
    if (r_responds(root, "loadViewIfNeeded")) {
        r_msg2_main(root, "loadViewIfNeeded", 0, 0, 0, 0);
    }

    uint64_t coverSheet = ch_resolve_cover_sheet_controller(root);
    // Some releases expose CSCoverSheetViewController directly as the root.
    if (!r_is_objc_ptr(coverSheet) && strstr(cls, "CSCoverSheet")) {
        coverSheet = root;
    }
    if (!r_is_objc_ptr(coverSheet)) return 0;
    if (r_responds(coverSheet, "loadViewIfNeeded")) {
        r_msg2_main(coverSheet, "loadViewIfNeeded", 0, 0, 0, 0);
    }

    uint64_t mainPage = r_responds(coverSheet, "mainPageContentViewController") ?
        r_msg2_main(coverSheet, "mainPageContentViewController", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(mainPage)) {
        mainPage = r_ivar_value(coverSheet, "_mainPageContentViewController");
    }
    if (!r_is_objc_ptr(mainPage)) return 0;
    if (r_responds(mainPage, "loadViewIfNeeded")) {
        r_msg2_main(mainPage, "loadViewIfNeeded", 0, 0, 0, 0);
    }

    char mainCls[96] = {0};
    ch_object_class_name(mainPage, mainCls, sizeof(mainCls));
    ch_logf("[DST:LOCK] lock target=%s 0x%llx\n",
           mainCls[0] ? mainCls : "main page", mainPage);
    return r_msg2_main(mainPage, "view", 0, 0, 0, 0);
}

static bool ch_remove_double_tap_from_view(uint64_t view, uint64_t assocKey, const char *tag)
{
    if (!r_is_objc_ptr(view) || !assocKey) return false;

    uint64_t existing = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject",
                                     view, assocKey, 0, 0, 0, 0, 0, 0);
    if (!r_is_objc_ptr(existing)) return false;

    r_msg2_main(view, "removeGestureRecognizer:", existing, 0, 0, 0);
    r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject",
                 view, assocKey, 0, 0, 0, 0, 0, 0);
    ch_logf("[DST:LOCK] removed window-level recognizer from %s view=0x%llx\n",
           tag ? tag : "view", view);
    return true;
}

bool ch_double_tap_to_lock(void)
{
    ch_journal_begin(CHTweakDoubleTapLock);
    ch_logf("[DST:LOCK] installing double-tap to lock\n");

    uint64_t clsSB = r_class("SpringBoard");
    uint64_t sb = r_is_objc_ptr(clsSB) ? r_msg2(clsSB, "sharedApplication", 0, 0, 0, 0) : 0;
    uint64_t selLock = r_sel("_simulateLockButtonPress");
    uint64_t assocKey = r_sel("chDoubleTapLockGesture");
    uint64_t catcherAssocKey = r_sel("chDoubleTapLockCatcher");
    if (!r_is_objc_ptr(sb) || !selLock || !assocKey || !catcherAssocKey) {
        ch_logf("[DST:LOCK] SpringBoard target missing\n");
        return false;
    }

    bool ok = false;
    uint64_t clsIC = r_class("SBIconController");
    uint64_t ctrl = r_is_objc_ptr(clsIC) ? r_msg2(clsIC, "sharedInstance", 0, 0, 0, 0) : 0;
    uint64_t mgr = ch_try_msg0(ctrl, "iconManager");
    uint64_t rootFC = ch_try_msg0(mgr, "rootFolderController");
    uint64_t homeView = ch_try_msg0(rootFC, "view");
    if (r_is_objc_ptr(homeView)) {
        // Remove the legacy recognizer attached to the entire root view. It
        // receives taps that bubble up from icons, so an accidental second
        // tap after launching an app could lock the device.
        (void)ch_remove_double_tap_from_view(
            homeView, assocKey, "legacy homescreen root");
    }
    int homeCatchers = ch_install_home_page_catchers(
        rootFC, sb, selLock, catcherAssocKey, assocKey);
    ok |= homeCatchers > 0;
    ch_logf("[DST:LOCK] homescreen empty-area catchers=%d\n", homeCatchers);

    // Older builds installed the recognizer on every SpringBoard window.
    // That also covered the passcode window, so a double tap while entering a
    // passcode invoked the lock action again. Remove those broad recognizers
    // before installing on the two intended surfaces only. The same pass finds
    // the cover sheet window. Only -windows itself is read on the main thread;
    // the retained snapshot is walked on the worker thread (1-2 round trips per
    // window instead of two ~23-round-trip main hops).
    uint64_t UIApplication = r_class("UIApplication");
    uint64_t app = r_is_objc_ptr(UIApplication) ?
        r_msg2_main(UIApplication, "sharedApplication", 0, 0, 0, 0) : 0;
    uint64_t windows = r_is_objc_ptr(app) ? r_msg2_main_retained(app, "windows") : 0;
    uint64_t windowList[80];
    int windowCount = r_array_items_of_class(windows, 0, windowList, 80);
    uint64_t coverWindowClass = r_class("SBCoverSheetWindow");
    uint64_t selKind = r_sel("isKindOfClass:");
    uint64_t coverWindow = 0;
    int removed = 0;
    for (int i = 0; i < windowCount; i++) {
        uint64_t window = windowList[i];
        if (ch_remove_double_tap_from_view(window, assocKey, "legacy window")) {
            removed++;
        }
        if (!coverWindow && r_is_objc_ptr(coverWindowClass) &&
            r_msg(window, selKind, coverWindowClass, 0, 0, 0)) {
            coverWindow = window;
            ch_logf("[DST:LOCK] cover sheet window[%d]=0x%llx\n", i, window);
        }
    }

    uint64_t lockView = ch_cover_sheet_main_page_view(coverWindow);
    bool lockScreenInstalled = r_is_objc_ptr(lockView) &&
        ch_install_double_tap_on_view(
            lockView, sb, selLock, assocKey,
            "lockscreen main page", true) != DTLockOutcomeFailed;
    ok |= lockScreenInstalled;
    r_release(windows);
    ch_logf("[DST:LOCK] legacyRemoved=%d lockscreen=%d passcodeExcluded=1\n",
           removed, lockScreenInstalled);
    if (ok) ch_journal_record(@"x", 1, 0, 0, 0, 0, 0);

    ch_logf("[DST:LOCK] result=%d\n", ok);
    return ok;
}


static void ch_remove_catcher_from_list(uint64_t list, uint64_t catcherAssocKey, uint64_t gestureAssocKey,
                                        int *removed)
{
    if (!r_is_objc_ptr(list)) return;
    uint64_t catcher = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject",
                                    list, catcherAssocKey, 0, 0, 0, 0, 0, 0);
    if (!r_is_objc_ptr(catcher)) return;
    (void)ch_remove_double_tap_from_view(catcher, gestureAssocKey, "home page catcher");
    r_msg2_main(catcher, "removeFromSuperview", 0, 0, 0, 0);
    // The association held the last reference besides the superview.
    r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject",
                 list, catcherAssocKey, 0, 1, 0, 0, 0, 0);
    (*removed)++;
}

int ch_remove_double_tap_to_lock(void)
{
    uint64_t gestureAssocKey = r_sel("chDoubleTapLockGesture");
    uint64_t catcherAssocKey = r_sel("chDoubleTapLockCatcher");
    if (!gestureAssocKey || !catcherAssocKey) return 0;
    int removed = 0;

    uint64_t clsIC = r_class("SBIconController");
    uint64_t ctrl = r_is_objc_ptr(clsIC) ? r_msg2(clsIC, "sharedInstance", 0, 0, 0, 0) : 0;
    uint64_t rootFC = ch_try_msg0(ch_try_msg0(ctrl, "iconManager"), "rootFolderController");
    if (r_is_objc_ptr(rootFC) &&
        r_responds(rootFC, "iconListViewCount") && r_responds(rootFC, "iconListViewAtIndex:")) {
        uint64_t count = r_msg2_main(rootFC, "iconListViewCount", 0, 0, 0, 0);
        if (count > 32) count = 32;
        for (uint64_t i = 0; i < count; i++) {
            uint64_t list = r_msg2_main(rootFC, "iconListViewAtIndex:", i, 0, 0, 0);
            ch_remove_catcher_from_list(list, catcherAssocKey, gestureAssocKey, &removed);
        }
    }
    if (r_is_objc_ptr(rootFC) && r_responds(rootFC, "iconListViews")) {
        uint64_t lists = r_msg2_main_retained(rootFC, "iconListViews");
        uint64_t items[48];
        int n = r_array_items_of_class(lists, 0, items, 48);
        for (int i = 0; i < n; i++) {
            ch_remove_catcher_from_list(items[i], catcherAssocKey, gestureAssocKey, &removed);
        }
        if (r_is_objc_ptr(lists)) r_release(lists);
    }

    uint64_t UIApplication = r_class("UIApplication");
    uint64_t app = r_is_objc_ptr(UIApplication) ?
        r_msg2_main(UIApplication, "sharedApplication", 0, 0, 0, 0) : 0;
    uint64_t windows = r_is_objc_ptr(app) ? r_msg2_main_retained(app, "windows") : 0;
    uint64_t windowList[80];
    int windowCount = r_array_items_of_class(windows, 0, windowList, 80);
    uint64_t coverWindowClass = r_class("SBCoverSheetWindow");
    uint64_t selKind = r_sel("isKindOfClass:");
    for (int i = 0; i < windowCount; i++) {
        if (ch_remove_double_tap_from_view(windowList[i], gestureAssocKey, "legacy window")) removed++;
        if (r_is_objc_ptr(coverWindowClass) && r_msg(windowList[i], selKind, coverWindowClass, 0, 0, 0)) {
            uint64_t lockView = ch_cover_sheet_main_page_view(windowList[i]);
            if (ch_remove_double_tap_from_view(lockView, gestureAssocKey, "lockscreen main page")) removed++;
        }
    }
    if (r_is_objc_ptr(windows)) r_release(windows);
    ch_logf("[DST:UNDO] double-tap to lock: removed %d recognizer(s)\n", removed);
    return removed;
}

