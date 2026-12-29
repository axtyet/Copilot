//
//  CHCarPlaySiri.m
//  lara-f2 — Cyanide Home/SpringBoard port
//
//  CarPlay without Siri (adapted from Cyanide carplay_siri.m, AGPL-3.0,
//  kolbicz/Cyanide). Uses lara's RemoteCall primitive to attach to the
//  running CarPlay process and patch DashBoard's Siri lock-out monitor for
//  this connection only.
//

#import "CHome.h"
#import "CHInternal.h"
#import <Foundation/Foundation.h>
#import <stdio.h>
#import <unistd.h>

extern uint64_t proc_find_by_name(const char *name);

static const char *const kCHCPSProcess = "CarPlay";
static const char *const kCHCPSPreferencesNotification = "AFPreferencesDidChangeNotification";

static uint64_t cps_method(const char *className, const char *selName)
{
    uint64_t cls = r_class(className);
    uint64_t sel = r_sel(selName);
    if (!r_is_objc_ptr(cls) || !sel) return 0;
    return r_dlsym_call(R_TIMEOUT, "class_getInstanceMethod", cls, sel, 0, 0, 0, 0, 0, 0);
}

static uint64_t cps_imp(uint64_t method)
{
    return method ? r_dlsym_call(R_TIMEOUT, "method_getImplementation", method, 0, 0, 0, 0, 0, 0, 0) : 0;
}

static uint64_t cps_true_imp(void)
{
    return cps_imp(cps_method("NSObject", "allowsWeakReference"));
}

static int cps_apply_in_session(void)
{
    uint64_t monitorGetter = cps_method("DBSiriMonitor", "siriEnabled");
    uint64_t assistantEnabled = cps_method("AFPreferences", "assistantIsEnabled");
    uint64_t trueImp = cps_true_imp();
    uint64_t notificationName = r_nsstr_retained(kCHCPSPreferencesNotification);
    ch_logf("[CARPLAY] siriEnabled=0x%llx assistantIsEnabled=0x%llx yes=0x%llx note=0x%llx\n",
            monitorGetter, assistantEnabled, trueImp, notificationName);
    if (!monitorGetter || !assistantEnabled || !trueImp || !notificationName) {
        ch_logf("[CARPLAY] This iOS version has no CarPlay Siri check. Nothing changed.\n");
        return CHCarPlayUnsupported;
    }

    if (cps_imp(monitorGetter) != trueImp) {
        uint64_t old = r_dlsym_call(R_TIMEOUT, "method_setImplementation", monitorGetter, trueImp, 0, 0, 0, 0, 0, 0);
        if (!old || cps_imp(monitorGetter) != trueImp) {
            ch_logf("[CARPLAY] swapping -[DBSiriMonitor siriEnabled] failed\n");
            return CHCarPlayFailed;
        }
    } else {
        ch_logf("[CARPLAY] -[DBSiriMonitor siriEnabled] already patched\n");
    }

    uint64_t originalAssistant = r_dlsym_call(R_TIMEOUT, "method_setImplementation",
                                              assistantEnabled, trueImp, 0, 0, 0, 0, 0, 0);
    if (!originalAssistant) {
        ch_logf("[CARPLAY] swapping -[AFPreferences assistantIsEnabled] failed\n");
        return CHCarPlayFailed;
    }
    uint64_t center = r_msg2(r_class("NSNotificationCenter"), "defaultCenter", 0, 0, 0, 0);
    bool posted = false;
    if (r_is_objc_ptr(center)) {
        r_msg2(center, "postNotificationName:object:", notificationName, 0, 0, 0);
        posted = r_last_call_ok();
    }
    usleep(1500000);
    if (originalAssistant != trueImp) {
        r_dlsym_call(R_TIMEOUT, "method_setImplementation", assistantEnabled, originalAssistant, 0, 0, 0, 0, 0, 0);
    }
    if (notificationName) r_release(notificationName);
    ch_logf("[CARPLAY] notification posted=%d, assistantIsEnabled restored\n", posted);
    if (!posted) {
        ch_logf("[CARPLAY] CarPlay was patched, but it didn't re-check Siri. Apply again.\n");
        return CHCarPlayFailed;
    }
    return CHCarPlayApplied;
}

bool ch_carplay_connected(void)
{
    return proc_find_by_name(kCHCPSProcess) != 0;
}

int ch_carplay_apply(void)
{
    if (!ch_carplay_connected()) {
        ch_logf("[CARPLAY] CarPlay isn't connected right now. Apply again while the car shows "
                "\"CarPlay Not Available\".\n");
        return CHCarPlayNotConnected;
    }

    RemoteCall *car = [[RemoteCall alloc] initWithProcess:@(kCHCPSProcess) useMigFilterBypass:NO];
    if (!car) {
        ch_logf("[CARPLAY] Couldn't attach to CarPlay.\n");
        return CHCarPlayFailed;
    }
    RemoteCall *previous = ch_remote_get_session();
    ch_remote_set_session(car);
    int result = CHCarPlayFailed;
    @try {
        result = cps_apply_in_session();
    } @catch (NSException *e) {
        ch_logf("[CARPLAY] exception: %s\n", e.reason.UTF8String);
    } @finally {
        ch_remote_set_session(previous);
        [car destroyRemoteCall];
    }
    if (result == CHCarPlayApplied) {
        ch_logf("[CARPLAY] CarPlay works without Siri until the car disconnects.\n");
    }
    return result;
}
