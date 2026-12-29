//
//  CHNewAppDots.m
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
// iOS 17 has no clear-all on SpringBoard's home screen service: reset the
// flags app by app (only the marked ones: a few hundred apps, so reading is
// cheap and setting is rare). Must run before the getters are forced to NO.
static int ch_dots_reset_apps(void)
{
    uint64_t ctrl = r_msg2(r_class("SBApplicationController"), "sharedInstance", 0, 0, 0, 0);
    uint64_t list = r_is_objc_ptr(ctrl) && r_responds(ctrl, "allApplications")
        ? r_msg2_main_retained(ctrl, "allApplications") : 0;
    if (!r_is_objc_ptr(list)) {
        ch_logf("[DST:DOTS] application list unavailable\n");
        return -1;
    }
    static uint64_t apps[1024];
    int n = r_array_items_of_class(list, r_class("SBApplication"), apps, 1024);
    int reset = 0;
    for (int i = 0; i < n; i++) {
        bool newly = r_msg2(apps[i], "_isNewlyInstalled", 0, 0, 0, 0) & 1;
        bool updated = r_msg2(apps[i], "_isRecentlyUpdated", 0, 0, 0, 0) & 1;
        if (newly) r_msg2_main(apps[i], "_setNewlyInstalled:", 0, 0, 0, 0);
        if (updated) r_msg2_main(apps[i], "_setRecentlyUpdated:", 0, 0, 0, 0);
        if (newly || updated) reset++;
    }
    r_release(list);
    ch_logf("[DST:DOTS] %d app(s), %d with a dot reset\n", n, reset);
    return reset;
}

// Redraws the name-label dot of the icons on every Home Screen page and in
// the dock.
static int ch_dots_refresh_icons(void)
{
    uint64_t ctrl = r_msg2_main(r_class("SBIconController"), "sharedInstance", 0, 0, 0, 0);
    uint64_t mgr = r_is_objc_ptr(ctrl) ? r_msg2_main(ctrl, "iconManager", 0, 0, 0, 0) : 0;
    uint64_t root = r_is_objc_ptr(mgr) ? r_msg2_main(mgr, "rootFolderController", 0, 0, 0, 0) : 0;
    uint64_t rootView = r_is_objc_ptr(root) ? r_msg2_main(root, "rootFolderView", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(rootView)) return 0;
    uint64_t lists[48];
    int nLists = 0;
    uint64_t pages = r_responds_main(rootView, "iconListViews") ? r_msg2_main_retained(rootView, "iconListViews") : 0;
    if (r_is_objc_ptr(pages)) {
        nLists = r_array_items_of_class(pages, r_class("SBIconListView"), lists, 47);
        r_release(pages);
    }
    uint64_t dock = r_responds_main(rootView, "dockListView") ? r_msg2_main(rootView, "dockListView", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(dock)) lists[nLists++] = dock;
    uint64_t iconViewCls = r_class("SBIconView");
    static uint64_t icons[128];
    int refreshed = 0;
    for (int l = 0; l < nLists; l++) {
        int n = ch_collect_views_main(lists[l], iconViewCls, icons, 128);
        for (int i = 0; i < n; i++) {
            if (!r_responds_main(icons[i], "_updateLabelAccessoryView")) continue;
            r_msg2_main(icons[i], "_updateLabelAccessoryView", 0, 0, 0, 0);
            refreshed++;
        }
    }
    return refreshed;
}

bool ch_hide_new_app_dots(void)
{
    ch_journal_begin(CHTweakNewAppDots);
    ch_logf("[DST:DOTS] hiding new app dots\n");
    // Existing ones. iOS 18: SpringBoard's own clear (what its home screen
    // service offers other processes), which drops the stored state and
    // refreshes the icons. iOS 17 doesn't have it: reset the apps' flags and
    // redraw the icons ourselves.
    uint64_t app = r_msg2(r_class("UIApplication"), "sharedApplication", 0, 0, 0, 0);
    uint64_t service = r_is_objc_ptr(app) ? r_ivar_value(app, "_homeScreenService") : 0;
    bool cleared = false, perApp = false;
    if (r_is_objc_ptr(service) && r_responds(service, "clearNewlyInstalledAndRecentlyUpdatedAppIndicators")) {
        r_msg2_main(service, "clearNewlyInstalledAndRecentlyUpdatedAppIndicators", 0, 0, 0, 0);
        cleared = r_last_main_ok();
    } else {
        perApp = true;
        cleared = ch_dots_reset_apps() >= 0;
    }

    // Future ones: the apps' own answer is "not new" until the next respring.
    bool newly = ch_force_method_zero("SBApplication", "_isNewlyInstalled");
    bool updated = ch_force_method_zero("SBApplication", "_isRecentlyUpdated");
    int refreshed = perApp ? ch_dots_refresh_icons() : 0;
    ch_logf("[DST:DOTS] existing cleared=%d (%s), icons redrawn=%d, hooks newlyInstalled=%d recentlyUpdated=%d\n",
           cleared, perApp ? "per app" : "home screen service", refreshed, newly, updated);
    return cleared && newly && updated;
}

