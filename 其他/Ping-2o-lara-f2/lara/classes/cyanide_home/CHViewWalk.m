//
//  CHViewWalk.m
//  lara-f2 — Cyanide Home/SpringBoard port
//
//  Ported from Cyanide's sb_walk.m (AGPL-3.0, kolbicz/Cyanide).
//

#import "CHViewWalk.h"
#import "CHRemote.h"

#import <Foundation/Foundation.h>

static uint64_t sw_msg(bool onMain, uint64_t obj, uint64_t sel,
                       uint64_t a, uint64_t b, uint64_t c, uint64_t d)
{
    return onMain ? r_msg_main(obj, sel, a, b, c, d)
                  : r_msg(obj, sel, a, b, c, d);
}

static uint64_t sw_safe_msg(bool onMain, uint64_t obj, const char *selname,
                            uint64_t a, uint64_t b, uint64_t c, uint64_t d)
{
    if (!obj) return 0;
    uint64_t sel = r_sel(selname);
    uint64_t rs  = r_sel("respondsToSelector:");
    if (!sel || !rs) return 0;
    if (!sw_msg(onMain, obj, rs, sel, 0, 0, 0)) return 0;
    return sw_msg(onMain, obj, sel, a, b, c, d);
}

static int ch_collect_views_impl(bool onMain, uint64_t root, uint64_t klass,
                                 uint64_t *out, int cap)
{
    if (!root || !klass || cap <= 0) return 0;

    uint64_t selSub    = r_sel("subviews");
    uint64_t selCnt    = r_sel("count");
    uint64_t selObj    = r_sel("objectAtIndex:");
    uint64_t selKind   = r_sel("isKindOfClass:");
    uint64_t selRet    = r_sel("retain");
    uint64_t selRel    = r_sel("release");

    enum { QMAX = 4096 };
    static uint64_t q[QMAX];
    int head = 0, tail = 0, found = 0, visited = 0;
    q[tail++] = root;
    while (head < tail && visited < QMAX) {
        uint64_t v = q[head++];
        visited++;
        if (!v) continue;
        if (sw_msg(onMain, v, selKind, klass, 0, 0, 0)) {
            if (found < cap) out[found++] = v;
            continue;
        }
        uint64_t subs = sw_msg(onMain, v, selSub, 0, 0, 0, 0);
        if (!subs) continue;
        sw_msg(onMain, subs, selRet, 0, 0, 0, 0);
        uint64_t cn = sw_msg(onMain, subs, selCnt, 0, 0, 0, 0);
        if (cn > 256) cn = 256;
        for (uint64_t i = 0; i < cn && tail < QMAX; i++) {
            uint64_t c = sw_msg(onMain, subs, selObj, i, 0, 0, 0);
            if (c) q[tail++] = c;
        }
        sw_msg(onMain, subs, selRel, 0, 0, 0, 0);
    }
    return found;
}

int ch_collect_views(uint64_t root, uint64_t klass, uint64_t *out, int cap)
{
    return ch_collect_views_impl(false, root, klass, out, cap);
}

int ch_collect_views_main(uint64_t root, uint64_t klass, uint64_t *out, int cap)
{
    return ch_collect_views_impl(true, root, klass, out, cap);
}

static int ch_collect_views_in_windows_impl(bool onMain, uint64_t klass,
                                            uint64_t *out, int cap)
{
    uint64_t clsApp = r_class("UIApplication");
    if (!clsApp) return 0;
    uint64_t app = sw_safe_msg(onMain, clsApp, "sharedApplication", 0, 0, 0, 0);
    if (!app) return 0;

    int n = 0;
    uint64_t wins = sw_safe_msg(onMain, app, "windows", 0, 0, 0, 0);
    if (wins) {
        uint64_t wc = sw_msg(onMain, wins, r_sel("count"), 0, 0, 0, 0);
        if (wc > 32) wc = 32;
        for (uint64_t i = 0; i < wc && n < cap; i++) {
            uint64_t w = sw_msg(onMain, wins, r_sel("objectAtIndex:"), i, 0, 0, 0);
            if (w) n += ch_collect_views_impl(onMain, w, klass, out + n, cap - n);
        }
    }
    if (n == 0) {
        uint64_t kw = sw_safe_msg(onMain, app, "keyWindow", 0, 0, 0, 0);
        if (kw) n += ch_collect_views_impl(onMain, kw, klass, out + n, cap - n);
    }
    return n;
}

int ch_collect_views_in_windows(uint64_t klass, uint64_t *out, int cap)
{
    return ch_collect_views_in_windows_impl(false, klass, out, cap);
}

int ch_collect_views_in_windows_main(uint64_t klass, uint64_t *out, int cap)
{
    return ch_collect_views_in_windows_impl(true, klass, out, cap);
}
