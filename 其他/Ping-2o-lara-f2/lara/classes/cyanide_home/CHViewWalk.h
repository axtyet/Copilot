//
//  CHViewWalk.h
//  lara-f2 — Cyanide Home/SpringBoard port
//
//  SpringBoard view-tree BFS helpers (ported from Cyanide's sb_walk.m,
//  AGPL-3.0, kolbicz/Cyanide; vphone bridge removed).
//

#ifndef CHVIEWWALK_H
#define CHVIEWWALK_H

#import <stdint.h>

int ch_collect_views(uint64_t root, uint64_t klass, uint64_t *out, int cap);
int ch_collect_views_main(uint64_t root, uint64_t klass, uint64_t *out, int cap);
int ch_collect_views_in_windows(uint64_t klass, uint64_t *out, int cap);
int ch_collect_views_in_windows_main(uint64_t klass, uint64_t *out, int cap);

#endif /* CHVIEWWALK_H */
