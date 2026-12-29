//
//  CHWakeAnimation.m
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
bool ch_zero_wake_animation(void)
{
    ch_journal_begin(CHTweakWakeAnimation);
    ch_logf("[DST:WAKE] zeroing wake animation\n");

    uint64_t cls = r_class("SBScreenWakeAnimationController");
    uint64_t ctrl = r_is_objc_ptr(cls) ? r_msg2(cls, "sharedInstance", 0, 0, 0, 0) : 0;
    uint64_t selFetch = r_sel("_animationSettingsForBacklightChangeSource:isWake:");
    if (!r_is_objc_ptr(ctrl) || !selFetch) {
        ch_logf("[DST:WAKE] wake animation controller missing\n");
        return false;
    }

    uint64_t outer = r_msg(ctrl, selFetch, 0, 1, 0, 0);
    if (!r_is_objc_ptr(outer)) {
        ch_logf("[DST:WAKE] outer settings nil\n");
        return false;
    }

    uint64_t outerCls = ch_object_class(outer);
    bool ok = true;
    ok &= ch_poke_double_ivar(outer, outerCls, "_backlightFadeDuration", 0.0);
    ok &= ch_poke_double_ivar(outer, outerCls, "_speedMultiplierForWake", 1000.0);
    ok &= ch_poke_double_ivar(outer, outerCls, "_speedMultiplierForLiftToWake", 1000.0);

    uint64_t target = ch_resolve_ivar_target(outer, outerCls, "_contentWakeSettings");
    uint64_t content = target ? ch_remote_read64(target) : 0;
    if (!r_is_objc_ptr(content)) {
        ch_logf("[DST:WAKE] _contentWakeSettings nil\n");
        return ok;
    }

    uint64_t contentCls = ch_object_class(content);
    ok &= ch_poke_double_ivar(content, contentCls, "_duration", 0.0);
    ok &= ch_poke_double_ivar(content, contentCls, "_speed", 1000.0);
    ok &= ch_poke_double_ivar(content, contentCls, "_delay", 0.0);
    ch_logf("[DST:WAKE] result=%d\n", ok);
    return ok;
}

