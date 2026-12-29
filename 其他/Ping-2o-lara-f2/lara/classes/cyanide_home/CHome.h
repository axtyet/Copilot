//
//  CHome.h
//  lara-f2 — Cyanide Home/SpringBoard port (umbrella header)
//
//  All ported Home Screen / SpringBoard / Lock Screen tweaks use lara's
//  existing primitives (mgr.sbProc RemoteCall, mgr.vfs/sbx file writes,
//  laramgr state). No Cyanide exploit/krw/offsets code is included.
//  Logic adapted from Cyanide (AGPL-3.0, github.com/kolbicz/Cyanide).
//

#ifndef CHOME_H
#define CHOME_H

#import <Foundation/Foundation.h>
#import <stdbool.h>
#import <stdint.h>
#import "CHRemote.h"
#import "CHViewWalk.h"

#ifdef __OBJC__

// MARK: - Shared types

typedef enum {
    CHTweakAppLibrary = 0,
    CHTweakIconFlyIn,
    CHTweakNewAppDots,
    CHTweakWakeAnimation,
    CHTweakBacklightFade,
    CHTweakDoubleTapLock,
    CHTweakDragCoefficient,
    CHTweakCount
} CHTweak;

typedef struct {
    bool includeDock;
    bool allowsRotation;
    double magnitude;
    double bounce;
    double friction;
    double resistance;
    double angularResistance;
    double explosionForce;
} CHGravityConfig;

typedef NS_ENUM(NSInteger, CHSBMatMode) {
    CHSBMatModeVisible = 0,
    CHSBMatModeColor = 1,
    CHSBMatModeDisabled = 2,
};

typedef struct {
    const char *key;
    const char *title;
    const char *icon;
    const char *recipes;
    double defaultBlur;
    bool plainTint;
} CHSBMatItem;

extern NSString * const kCHSBMatConfigKey;
const CHSBMatItem *ch_sbmat_items(void);
bool ch_sbmat_apply(NSDictionary<NSString *, NSDictionary *> *config, NSString **why);
bool ch_sbmat_apply_saved(char *whyOut, size_t whyLen);

typedef void (^CHLayoutProgressHandler)(int pagesDone, int pagesTotal,
                                        int iconsDone, int iconsTotal);

// CarPlay result codes (CHCarPlay*)
enum {
    CHCarPlayApplied = 0,
    CHCarPlayNotConnected = 1,
    CHCarPlayUnsupported = 2,
    CHCarPlayFailed = 3,
};

// MARK: - Home Screen / SpringBoard / Lock Screen functions

// Layout Extras
void ch_layout_prepare_device_info(void);
void ch_layout_set_progress_handler(CHLayoutProgressHandler handler);
bool ch_layout_home_spacing_in_session(double extraLeft, double extraRight, double extraTop, double extraBottom);
bool ch_layout_dock_spacing_in_session(double extraLeft, double extraRight);
bool ch_layout_home_scale_in_session(double scale);
bool ch_layout_dock_scale_in_session(double scale);
bool ch_layout_apply_in_session(double extraLeft, double extraRight, double extraTop, double extraBottom,
                                double dockLeft, double dockRight, double homeScale, double dockScale);
bool ch_layout_restore_in_session(void);

// SpringBoard memory-patch tweaks
bool ch_disable_app_library(void);
bool ch_disable_icon_fly_in(void);
bool ch_hide_new_app_dots(void);
bool ch_zero_wake_animation(void);
bool ch_zero_backlight_fade(void);
bool ch_double_tap_to_lock(void);
bool ch_extend_lockscreen_duration(long long seconds);
long long ch_read_lockscreen_duration(void);
bool ch_clear_lockscreen_duration(void);
bool ch_drag_coefficient_apply(double coefficient);

// Undo journal
void ch_journal_begin(CHTweak tweak);
void ch_journal_write(uint64_t addr, const void *newValue, int size, uint64_t obj, uint64_t cls);
void ch_journal_method(uint64_t method, uint64_t origImp, uint64_t patchedImp);
bool ch_tweak_undo_pending(CHTweak tweak);
bool ch_tweak_undo(CHTweak tweak);
bool ch_tweak_undo_pending_i(int tweak);
bool ch_tweak_undo_i(int tweak);

// Axon Lite
bool ch_axonlite_apply(void);
bool ch_axonlite_reset_selection(void);
bool ch_axonlite_stop(void);
bool ch_axonlite_stop_fast(void);
void ch_axonlite_forget(void);
bool ch_axonlite_initial_cache_ready(void);

// App Switcher Grid
bool ch_appswitchergrid_apply(void);
bool ch_appswitchergrid_stop(void);
void ch_appswitchergrid_forget(void);

// iPad Dock (floating dock)
bool ch_floatingdock_apply(void);
bool ch_floatingdock_relayout(void);
bool ch_floatingdock_has_state(void);
bool ch_floatingdock_stop(void);
void ch_floatingdock_forget(void);


// CarPlay without Siri
bool ch_carplay_connected(void);
int ch_carplay_apply(void);

// SBCustomizer (Cyanide delta)
bool ch_sbcustomizer_apply(int dockIcons, int hsCols, int hsRows, bool hideLabels,
                           bool arrangePages, int firstPageIcons, int otherPageIcons,
                           bool autoDockApp, const char *dockAppBundleID);
int ch_sbcustomizer_hide_home_labels(void);
bool ch_sbcustomizer_set_home_labels_hidden(bool hidden);
int ch_sbcustomizer_swizzle_home_labels_hidden(void);
int ch_sbcustomizer_restore_home_labels(void);
int ch_sbcustomizer_home_labels_hook_active(void);
void ch_sbcustomizer_forget_home_labels_hook_state(void);
int ch_sbcustomizer_set_dock_labels(bool show, bool mayForceShowLabels);
int ch_sbcustomizer_swizzle_labels_shown(void);
uint64_t ch_sbcustomizer_current_page_token(void);

// Switcher Auto-Close
bool ch_autoclose_apply_array(NSArray<NSString *> *bundleIDs);
bool ch_autoclose_apply(const char *bundleIDs);
bool ch_autoclose_stop(void);
void ch_autoclose_forget(void);

// Gravity Lite
bool ch_gravity_apply(CHGravityConfig config);
bool ch_gravity_apply_ex(bool includeDock, bool allowsRotation, double magnitude, double bounce,
                         double friction, double resistance, double angularResistance, double explosionForce);
bool ch_gravity_stop(void);
bool ch_gravity_explosion(double force);
bool ch_gravity_update_angle(double angle, double magnitude);
void ch_gravity_forget(void);

// Home Bar helper (Swift view uses mgr.vfs for file backup/zero/restore)

#endif /* __OBJC__ */

#endif /* CHOME_H */
