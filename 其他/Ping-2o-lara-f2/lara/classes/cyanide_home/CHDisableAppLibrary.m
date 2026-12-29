//
//  CHDisableAppLibrary.m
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
bool ch_disable_app_library_flags_on_target(uint64_t obj, const char *tag)
{
    if (!r_is_objc_ptr(obj)) return false;

    struct {
        const char *setter;
        const char *getter;
    } properties[] = {
        { "setAppLibraryAllowed:", "isAppLibraryAllowed" },
        { "setAllowsAppLibrary:", "allowsAppLibrary" },
        { "setAppLibraryEnabled:", "isAppLibraryEnabled" },
        { "setLibraryEnabled:", "isLibraryEnabled" },
        { "setShowsAppLibrary:", "showsAppLibrary" },
    };

    bool changed = false;
    for (size_t i = 0; i < sizeof(properties) / sizeof(properties[0]); i++) {
        if (!r_responds(obj, properties[i].setter)) {
            ch_logf("[DST:APPLIB] %s %s absent\n", tag, properties[i].setter);
            continue;
        }
        r_msg2_main(obj, properties[i].setter, 0, 0, 0, 0);
        bool verified = r_last_main_ok();
        bool hasGetter = r_responds(obj, properties[i].getter);
        if (verified && hasGetter) {
            uint64_t value = r_msg2_main(obj, properties[i].getter, 0, 0, 0, 0);
            verified = r_last_main_ok() && value == 0;
        }
        // No getter: a setter whose reply confirms it ran is the best
        // evidence available (as before). Counting it as unverified made App
        // Library report failure on objects where the change did apply.
        ch_logf("[DST:APPLIB] %s via %s verified=%d\n",
               tag, properties[i].setter, verified);
        changed |= verified;
    }

    uint64_t cls = ch_object_class(obj);
    const char *ivars[] = {
        "_canPresentOverscrollLibraryForPageTransition",
        "_appLibraryAllowed",
        "_allowsAppLibrary",
        "_appLibraryEnabled",
        "_libraryEnabled",
        "_showsAppLibrary",
        NULL,
    };
    for (int i = 0; ivars[i]; i++) {
        if (!ch_poke_bool_ivar(obj, cls, ivars[i], false)) {
            ch_logf("[DST:APPLIB] %s ivar %s unresolved\n", tag, ivars[i]);
        } else {
            changed = true;
        }
    }
    return changed;
}

bool ch_set_trailing_controllers(uint64_t obj, uint64_t value, const char *tag)
{
    if (!r_is_objc_ptr(obj)) return false;

    const char *setters[] = {
        "setTrailingCustomViewControllers:",
        "_setTrailingCustomViewControllers:",
    };
    for (size_t i = 0; i < sizeof(setters) / sizeof(setters[0]); i++) {
        if (!r_responds(obj, setters[i])) continue;
        r_msg2_main(obj, setters[i], value, 0, 0, 0);
        bool ok = r_last_main_ok();
        ch_logf("[DST:APPLIB] %s via %s confirmed=%d\n", tag, setters[i], ok);
        return ok;
    }

    uint64_t cls = ch_object_class(obj);
    return ch_poke_pointer_ivar(obj, cls, "_trailingCustomViewControllers", value);
}

bool ch_set_trailing_controller(uint64_t obj, uint64_t value, const char *tag)
{
    if (!r_is_objc_ptr(obj)) return false;

    const char *setters[] = {
        "setTrailingCustomViewController:",
        "_setTrailingCustomViewController:",
    };
    for (size_t i = 0; i < sizeof(setters) / sizeof(setters[0]); i++) {
        if (!r_responds(obj, setters[i])) continue;
        r_msg2_main(obj, setters[i], value, 0, 0, 0);
        bool ok = r_last_main_ok();
        ch_logf("[DST:APPLIB] %s via %s confirmed=%d\n", tag, setters[i], ok);
        return ok;
    }

    // No ivar fallback. Writing _trailingCustomViewController directly skips the
    // setter's teardown, so it cannot remove a page that has already been built
    // -- proven on iOS 17, where the poke "succeeded" on both the root folder
    // controller and its view while the App Library stayed on screen -- and it
    // overwrites a strong reference without releasing it. The manager's real
    // setter above is what does the work; the gate hooks handle iOS 17.
    ch_logf("[DST:APPLIB] %s has no trailing-controller setter; skipped\n", tag);
    return false;
}

bool ch_clear_overlay_library_controller(uint64_t mgr)
{
    if (!r_is_objc_ptr(mgr)) return false;

    if (r_responds(mgr, "setOverlayLibraryViewController:")) {
        r_msg2_main(mgr, "setOverlayLibraryViewController:", 0, 0, 0, 0);
        bool ok = r_last_main_ok();
        ch_logf("[DST:APPLIB] iconManager via setOverlayLibraryViewController: confirmed=%d\n",
               ok);
        return ok;
    }

    uint64_t cls = ch_object_class(mgr);
    bool ok = ch_poke_pointer_ivar(mgr, cls, "_overlayLibraryViewController", 0);
    if (ok) ch_logf("[DST:APPLIB] iconManager via _overlayLibraryViewController\n");
    return ok;
}

bool ch_force_object_method_nil(uint64_t obj,
                                       const char *className,
                                       const char *selectorName,
                                       uint64_t argument)
{
    uint64_t cls = r_class(className);
    uint64_t selector = r_sel(selectorName);
    uint64_t NSObject = r_class("NSObject");
    uint64_t falseSelector = r_sel("isProxy");
    if (!r_is_objc_ptr(obj) || !r_is_objc_ptr(cls) || !selector ||
        !r_is_objc_ptr(NSObject) || !falseSelector) return false;

    uint64_t method = r_dlsym_call(
        R_TIMEOUT, "class_getInstanceMethod",
        cls, selector, 0, 0, 0, 0, 0, 0);
    uint64_t falseMethod = r_dlsym_call(
        R_TIMEOUT, "class_getInstanceMethod",
        NSObject, falseSelector, 0, 0, 0, 0, 0, 0);
    uint64_t falseIMP = falseMethod
        ? r_dlsym_call(R_TIMEOUT, "method_getImplementation",
                       falseMethod, 0, 0, 0, 0, 0, 0, 0)
        : 0;
    if (!method || !falseIMP) {
        ch_logf("[DST:APPLIB] hook %s.%s unavailable (method=0x%llx falseIMP=0x%llx)\n",
               className, selectorName, method, falseIMP);
        return false;
    }

    uint64_t oldIMP = r_dlsym_call(
        R_TIMEOUT, "method_setImplementation",
        method, falseIMP, 0, 0, 0, 0, 0, 0);
    uint64_t value = r_msg2_main(obj, selectorName, argument, 0, 0, 0);
    ch_logf("[DST:APPLIB] hooked %s.%s oldIMP=0x%llx value=0x%llx\n",
           className, selectorName, oldIMP, value);
    return oldIMP != 0 && value == 0;
}


bool ch_disable_app_library_singular_path(uint64_t mgr,
                                                 uint64_t rootFC,
                                                 uint64_t rootView)
{
    bool trailingOK = false;

    uint64_t iconController = ch_try_msg0(mgr, "iconController");
    uint64_t iconModel = ch_try_msg0(mgr, "iconModel");
    uint64_t managerConfig = ch_try_msg0(mgr, "configuration");
    bool flagsOK = false;

    // Exact writable iOS 17 property from SBHIconManager.h. Keep this
    // explicit instead of relying on the speculative cross-version list so
    // the log always records its before/after state.
    if (r_responds(mgr, "setCanPresentOverscrollLibraryForPageTransition:") &&
        r_responds(mgr, "canPresentOverscrollLibraryForPageTransition")) {
        uint64_t before = r_msg2_main(
            mgr, "canPresentOverscrollLibraryForPageTransition", 0, 0, 0, 0);
        r_msg2_main(mgr, "setCanPresentOverscrollLibraryForPageTransition:",
                    0, 0, 0, 0);
        uint64_t after = r_msg2_main(
            mgr, "canPresentOverscrollLibraryForPageTransition", 0, 0, 0, 0);
        ch_logf("[DST:APPLIB] iconManager canPresentOverscrollLibrary %llu -> %llu\n",
               before, after);
        flagsOK |= after == 0;
    } else {
        ch_logf("[DST:APPLIB] iconManager overscroll-library property unavailable\n");
    }

    // On iOS 17 none of these five setters exists on any class, and the only
    // ivar that resolves is the manager's _canPresentOverscrollLibraryForPage-
    // Transition, already handled above. Sweeping the other five targets costs
    // ~60 remote round trips to learn nothing, so restrict it to the manager
    // there. Later versions keep the full sweep.
    bool ios17 = ch_ios_major_version() == 17;
    flagsOK |= ch_disable_app_library_flags_on_target(mgr, "iconManager");
    if (!ios17) {
        flagsOK |= ch_disable_app_library_flags_on_target(iconController, "iconController");
        flagsOK |= ch_disable_app_library_flags_on_target(iconModel, "iconModel");
        flagsOK |= ch_disable_app_library_flags_on_target(managerConfig, "iconManager.configuration");
        flagsOK |= ch_disable_app_library_flags_on_target(rootFC, "rootFolderController");
        flagsOK |= ch_disable_app_library_flags_on_target(rootView, "rootFolderView");
    }

    // Exact iOS 17 SBHIconManager state from the 17.5 SpringBoardHome
    // headers. Clear an in-flight/visible library before detaching the
    // trailing controller, then force its overscroll presenter to reconcile.
    if (r_responds(mgr, "setMainDisplayLibraryViewVisible:libraryViewTransitioning:")) {
        r_msg2_main(mgr, "setMainDisplayLibraryViewVisible:libraryViewTransitioning:",
                    0, 0, 0, 0);
        ch_logf("[DST:APPLIB] iconManager main library visible=0 transitioning=0\n");
    } else {
        if (r_responds(mgr, "setMainDisplayLibraryViewVisible:")) {
            r_msg2_main(mgr, "setMainDisplayLibraryViewVisible:", 0, 0, 0, 0);
        }
        if (r_responds(mgr, "setMainDisplayLibraryViewVisibilityTransitioning:")) {
            r_msg2_main(mgr, "setMainDisplayLibraryViewVisibilityTransitioning:",
                        0, 0, 0, 0);
        }
    }

    trailingOK |= ch_set_trailing_controller(mgr, 0, "iconManager");
    (void)ch_clear_overlay_library_controller(mgr);
    trailingOK |= ch_set_trailing_controller(rootFC, 0, "rootFolderController");

    if (r_is_objc_ptr(rootView)) {
        trailingOK |= ch_set_trailing_controller(rootView, 0, "rootFolderView");
    }

    if (r_responds(mgr, "_updateOverscrollModalLibraryForScrollToPresented:")) {
        r_msg2_main(mgr, "_updateOverscrollModalLibraryForScrollToPresented:",
                    0, 0, 0, 0);
        ch_logf("[DST:APPLIB] iconManager reconciled overscroll presenter hidden\n");
    }

    // SBRootFolderController caches its page topology. Clearing the manager's
    // trailing controller alone does not necessarily remove the already
    // constructed trailing page until SBHIconManager performs a forced
    // relayout (both selectors are present in the iOS 17.5 headers).
    if (r_responds(mgr, "setNeedsRelayout:")) {
        r_msg2_main(mgr, "setNeedsRelayout:", 1, 0, 0, 0);
    }
    if (r_responds(mgr, "layoutIconListsWithAnimationType:forceRelayout:")) {
        r_msg2_main(mgr, "layoutIconListsWithAnimationType:forceRelayout:",
                    0, 1, 0, 0);
        ch_logf("[DST:APPLIB] iconManager forced root-page relayout\n");
    } else if (r_responds(mgr, "relayout")) {
        r_msg2_main(mgr, "relayout", 0, 0, 0, 0);
        ch_logf("[DST:APPLIB] iconManager relayout fallback\n");
    }

    ch_logf("[DST:APPLIB] singular flags=%d trailing=%d\n",
           flagsOK, trailingOK);
    return flagsOK && trailingOK;
}


void ch_main_set_needs_layout(uint64_t view, const char *tag)
{
    if (!r_is_objc_ptr(view)) return;

    if (r_responds(view, "setNeedsLayout")) {
        uint64_t sel = r_sel("setNeedsLayout");
        r_perform_main(view, sel, 0, false);
        ch_logf("[DST]   %s setNeedsLayout\n", tag);
    }
}

void ch_refresh_root_folder_after_app_library_change(uint64_t rootFC, uint64_t rootView)
{
    ch_logf("[DST:APPLIB] marking root folder views dirty\n");

    if (r_is_objc_ptr(rootFC) &&
        r_responds(rootFC, "currentIconListView")) {
        uint64_t currentList = r_msg2(rootFC, "currentIconListView", 0, 0, 0, 0);
        ch_main_set_needs_layout(currentList, "currentIconListView");
    }

    ch_main_set_needs_layout(rootView, "rootFolderView");

    uint64_t fcView = ch_try_msg0(rootFC, "view");
    if (fcView != rootView) {
        ch_main_set_needs_layout(fcView, "rootFolderController.view");
    }
}

bool ch_disable_app_library(void)
{
    ch_journal_begin(CHTweakAppLibrary);
    ch_logf("[DST:APPLIB] disabling app library\n");

    uint64_t clsIC = r_class("SBIconController");
    uint64_t ctrl = r_is_objc_ptr(clsIC) ? r_msg2(clsIC, "sharedInstance", 0, 0, 0, 0) : 0;
    uint64_t mgr = ch_try_msg0(ctrl, "iconManager");
    uint64_t rootFC = ch_try_msg0(mgr, "rootFolderController");
    if (!r_is_objc_ptr(rootFC)) {
        ch_logf("[DST:APPLIB] rootFolderController nil\n");
        return false;
    }

    uint64_t rootView = ch_try_msg0(rootFC, "rootFolderView");
    if (!r_is_objc_ptr(rootView)) {
        ch_logf("[DST:APPLIB] rootFolderView nil\n");
    }

    bool ok = false;
    if (ch_ios_major_version() == 17) {
        ch_logf("[DST:APPLIB] using iOS 17 singular controller path\n");
        ch_log_target("SBIconController", ctrl);
        ch_log_target("iconManager", mgr);
        ch_log_target("iconManager.iconController", ch_try_msg0(mgr, "iconController"));
        ch_log_target("iconManager.iconModel", ch_try_msg0(mgr, "iconModel"));
        ch_log_target("iconManager.configuration", ch_try_msg0(mgr, "configuration"));
        ch_log_target("rootFolderController", rootFC);
        ch_log_target("rootFolderView", rootView);

        // SBIconController is SBHIconManager's delegate on iOS 17. Stop the
        // manager from sourcing library controllers.
        bool librarySourceHookOK = ch_force_object_method_nil(
            ctrl, "SBIconController", "libraryViewControllersForIconManager:", mgr);

        // A class dump of this device's SpringBoard (iOS 17.3.1) settled what
        // the previous approach got wrong. None of setAppLibraryAllowed:,
        // setAllowsAppLibrary:, setAppLibraryEnabled:, setLibraryEnabled: or
        // setShowsAppLibrary: exists anywhere on iOS 17, and neither
        // SBRootFolderController nor SBRootFolderView has a
        // setTrailingCustomViewController: -- the old code fell back to writing
        // the ivar directly, which cannot tear down a page already built.
        //
        // What does exist are getters with no setters, so the way to switch the
        // page off is to change the answers:
        //   SBIconController -isAppLibrarySupported     the master gate
        //   SBIconController -isAppLibraryAllowed       (on the controller, NOT
        //                                                the manager, which is
        //                                                where it was looked for)
        //   SBRootFolderView -_trailingCustomPageCount  the page itself
        //   SBRootFolderView -_trailingCustomViewShouldBeIndicatedInPageControl
        //                                               the page-control dot
        int gateHooks = 0;
        gateHooks += ch_force_method_zero("SBIconController", "isAppLibrarySupported");
        gateHooks += ch_force_method_zero("SBIconController", "isAppLibraryAllowed");
        gateHooks += ch_force_method_zero("SBRootFolderView", "_trailingCustomPageCount");
        gateHooks += ch_force_method_zero("SBRootFolderView",
                                          "_trailingCustomViewShouldBeIndicatedInPageControl");
        ch_logf("[DST:APPLIB] iOS 17 gate hooks installed=%d/4\n", gateHooks);

        ok = ch_disable_app_library_singular_path(mgr, rootFC, rootView);
        ok = ok || gateHooks > 0;

        // The hook is deliberately NOT folded into the result. It is one of
        // three independent things this path attempts, and ANDing it in meant a
        // path that had actually worked still reported failure. Log it instead.
        if (ok || librarySourceHookOK) {
            ch_refresh_root_folder_after_app_library_change(rootFC, rootView);
        }
        ch_logf("[DST:APPLIB] iOS 17 library source hook=%d gates=%d singular=%d\n",
               librarySourceHookOK, gateHooks, ok);
        ok = ok || librarySourceHookOK;
        ch_logf("[DST:APPLIB] result=%d\n", ok);
        return ok;
    }

    uint64_t NSArray = r_class("NSArray");
    uint64_t emptyArr = r_is_objc_ptr(NSArray) ? r_msg2(NSArray, "new", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(emptyArr)) {
        emptyArr = r_is_objc_ptr(NSArray) ? r_msg2(NSArray, "array", 0, 0, 0, 0) : 0;
    }
    if (!r_is_objc_ptr(emptyArr)) {
        ch_logf("[DST:APPLIB] empty NSArray failed\n");
        return false;
    }

    ok = false;
    ok |= ch_set_trailing_controllers(rootFC, emptyArr, "rootFolderController");

    if (r_is_objc_ptr(rootView)) {
        ok |= ch_set_trailing_controllers(rootView, emptyArr, "rootFolderView");
    }

    if (!ok && ch_ios_major_version() != 17) {
        ch_logf("[DST:APPLIB] plural path failed; trying singular controller fallback\n");
        ok = ch_disable_app_library_singular_path(mgr, rootFC, rootView);
    }

    if (ok) ch_refresh_root_folder_after_app_library_change(rootFC, rootView);

    ch_logf("[DST:APPLIB] result=%d\n", ok);
    return ok;
}

