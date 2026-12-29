//
//  CHLockScreenDuration.m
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
// Extend Lock Screen Duration.
//
// The lock screen's dim-then-sleep floor is the SpringBoard preference
// `SBMinimumLockscreenIdleTime` (domain com.apple.springboard), read by
// SBIdleTimerGlobalStateMonitor; -[SBIdleTimerDescriptorFactory
// sanitizeDescriptorForLockscreenDefaults:] then floors every lock-screen
// interval with max(interval, minimumLockscreenIdleTime). Setting this
// preference gives an EXACT seconds value (not the coarse idleTimerDuration
// enum buckets) and PERSISTS across respring and reboot.
//
// Because this runs inside SpringBoard via RemoteCall, writing SpringBoard's own
// defaults domain is permitted, so NSUserDefaults here IS com.apple.springboard.
// The monitor reads the preference when it initializes, so this takes effect on
// the next respring (confirmed on device: 30 -> exactly 30s). We do NOT poke the
// monitor ivar (its getter is a block; overwriting it crashes SpringBoard).
bool ch_extend_lockscreen_duration(long long seconds)
{
    if (seconds < 1) seconds = 1;
    ch_logf("[DST:LSD] setting SBMinimumLockscreenIdleTime=%llds in com.apple.springboard\n",
           seconds);

    uint64_t NSUserDefaults = r_class("NSUserDefaults");
    uint64_t ud = r_is_objc_ptr(NSUserDefaults)
        ? r_msg2_main(NSUserDefaults, "standardUserDefaults", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(ud)) {
        ch_logf("[DST:LSD] standardUserDefaults unavailable\n");
        return false;
    }

    uint64_t key = r_cfstr("SBMinimumLockscreenIdleTime");
    if (!key) {
        ch_logf("[DST:LSD] key string alloc failed\n");
        return false;
    }

    // -[NSUserDefaults setDouble:forKey:] — signature v@:d@, so the double is a
    // real fp argument; marshal it via the raw (NSInvocation-backed) call.
    double val = (double)seconds;
    r_msg2_main_raw(ud, "setDouble:forKey:", &val, sizeof(val),
                    &key, sizeof(key), NULL, 0, NULL, 0);
    r_msg2_main(ud, "synchronize", 0, 0, 0, 0);

    // Read back for the log (integerValue returns in x0, easy to print).
    uint64_t num = r_msg2_main(ud, "objectForKey:", key, 0, 0, 0);
    long long got = r_is_objc_ptr(num)
        ? (long long)r_msg2_main(num, "integerValue", 0, 0, 0, 0) : -1;
    ch_logf("[DST:LSD] wrote pref; readback=%lld (respring to apply; persists)\n", got);
    return got == seconds;
}

// Read the currently-configured lock-screen floor. Because this runs inside
// SpringBoard, NSUserDefaults here IS com.apple.springboard, so we read back
// exactly what the write side stored. Returns the seconds value, 0 when the key
// is unset (stock timing), or -1 on failure.
long long ch_read_lockscreen_duration(void)
{
    uint64_t NSUserDefaults = r_class("NSUserDefaults");
    uint64_t ud = r_is_objc_ptr(NSUserDefaults)
        ? r_msg2_main(NSUserDefaults, "standardUserDefaults", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(ud)) {
        ch_logf("[DST:LSD] standardUserDefaults unavailable\n");
        return -1;
    }

    uint64_t key = r_cfstr("SBMinimumLockscreenIdleTime");
    if (!key) {
        ch_logf("[DST:LSD] key string alloc failed\n");
        return -1;
    }

    uint64_t num = r_msg2_main(ud, "objectForKey:", key, 0, 0, 0);
    if (!r_is_objc_ptr(num)) {
        ch_logf("[DST:LSD] SBMinimumLockscreenIdleTime not set (stock)\n");
        return 0;
    }

    long long got = (long long)r_msg2_main(num, "integerValue", 0, 0, 0, 0);
    ch_logf("[DST:LSD] current SBMinimumLockscreenIdleTime=%lld\n", got);
    return got;
}


bool ch_clear_lockscreen_duration(void)
{
    uint64_t NSUserDefaults = r_class("NSUserDefaults");
    uint64_t ud = r_is_objc_ptr(NSUserDefaults)
        ? r_msg2_main(NSUserDefaults, "standardUserDefaults", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(ud)) {
        ch_logf("[LSD] standardUserDefaults unavailable\n");
        return false;
    }
    uint64_t key = r_cfstr("SBMinimumLockscreenIdleTime");
    if (!key) return false;
    r_msg2_main(ud, "removeObjectForKey:", key, 0, 0, 0);
    r_msg2_main(ud, "synchronize", 0, 0, 0, 0);
    uint64_t num = r_msg2_main(ud, "objectForKey:", key, 0, 0, 0);
    bool removed = !r_is_objc_ptr(num);
    ch_logf("[LSD] removed SBMinimumLockscreenIdleTime: %d (respring to apply)\n", removed);
    return removed;
}
