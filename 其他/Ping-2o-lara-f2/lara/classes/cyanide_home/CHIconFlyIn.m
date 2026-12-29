//
//  CHIconFlyIn.m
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
bool ch_disable_icon_fly_in(void)
{
    ch_journal_begin(CHTweakIconFlyIn);
    ch_logf("[DST:FLYIN] disabling icon fly-in animation\n");

    uint64_t cls = r_class("SBCoverSheetPresentationManager");
    uint64_t mgr = r_is_objc_ptr(cls) ? r_msg2(cls, "sharedInstance", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(mgr)) {
        ch_logf("[DST:FLYIN] presentation manager missing\n");
        return false;
    }

    uint64_t mgrCls = ch_object_class(mgr);
    bool ok = true;
    ok &= ch_poke_double_ivar(mgr, mgrCls, "_iconFlyInTension", 1.0e6);
    ok &= ch_poke_double_ivar(mgr, mgrCls, "_iconFlyInFriction", 1.0e6);
    ok &= ch_poke_double_ivar(mgr, mgrCls, "_iconFlyInInteractiveResponseMin", 0.0001);
    ok &= ch_poke_double_ivar(mgr, mgrCls, "_iconFlyInInteractiveResponseMax", 0.0001);
    ok &= ch_poke_double_ivar(mgr, mgrCls, "_iconFlyInInteractiveDampingRatioMin", 1.0);
    ok &= ch_poke_double_ivar(mgr, mgrCls, "_iconFlyInInteractiveDampingRatioMax", 1.0);
    ch_logf("[DST:FLYIN] result=%d\n", ok);
    return ok;
}

