#!/usr/bin/env python3
"""双指手势提示：触发过一次就永久不再提示（UserDefaults，App 更新不清），没触发过仍每次启动提示一次。"""
import pathlib, re, sys
root = pathlib.Path(__file__).resolve().parent.parent / 'HongGuo' / 'Player'
con = (root / 'HGConsolePane.swift').read_text(encoding='utf-8')
ply = (root / 'HGPlayerScreen.swift').read_text(encoding='utf-8')
errs = []
if 'UserDefaults.standard.set(true, forKey: usedKey)' not in con: errs.append('markUsed 没写 UserDefaults')
if 'static let usedKey = "hg.hint.twoFingerUsed"' not in con: errs.append('usedKey 变了')
if 'guard !HGGestureHint.used, !HGGestureHint.consoleShown' not in con: errs.append('触控板提示没判断 used')
if 'guard !HGGestureHint.used, !HGGestureHint.playerShown' not in ply: errs.append('播放页提示没判断 used')
if con.count('HGGestureHint.markUsed()') < 2: errs.append('触控板双指滑/双指双击没记录')
if 'private func openAllEpisodes() {\n        HGGestureHint.markUsed()' not in ply: errs.append('双指左滑没记录')
if 'onTwoFingerSwipeRight: { HGGestureHint.markUsed(); goBack() }' not in ply: errs.append('双指右滑没记录')
# 返回键不能记录（不是手势）
m = re.search(r'private func goBack\(\)[^\n]*', ply)
if m and 'markUsed' in m.group(0): errs.append('goBack 不应记录')
print('\n'.join(errs) or 'ok'); sys.exit(1 if errs else 0)
