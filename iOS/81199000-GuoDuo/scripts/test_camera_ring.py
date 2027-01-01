#!/usr/bin/env python3
"""沉浸式进度圈：直板机套灵动岛、Duo 外屏套前摄；刘海屏不画；设置里能关。"""
from pathlib import Path
import sys
root = Path(__file__).resolve().parents[1]
ring = (root / "HongGuo/Player/HGCameraRing.swift").read_text()
screen = (root / "HongGuo/Player/HGPlayerScreen.swift").read_text()
mine = (root / "HongGuo/UI/HGMineView.swift").read_text()
fail = 0
def check(ok, msg):
    global fail
    print(("PASS " if ok else "FAIL ") + msg); fail += 0 if ok else 1
check("reservedRegions(kind: .occlusion)" in ring and "f.width < 70, f.height < 70" in ring, "Duo 外屏：只认小块挖孔，不认整条状态栏")
check("if DYDuoMetrics.isDuoHardware { return nil }" in ring, "Duo 没有挖孔（内屏）时不去猜灵动岛")
check("rect.minY > 4, rect.width > rect.height * 2" in ring, "刘海（贴顶）不算灵动岛")
check("window.convert(rect, from: screen.fixedCoordinateSpace)" in ring, "横屏时转到当前方向")
check("if clean && !consoleShown {" in screen and "else if cameraRing { HGCameraRing(session: session) }" in screen, "只在沉浸式、非触控板时画")
check(".statusBarHidden((clean && !keepsStatus) || phoneWide)" in screen and "innerStatus && onInner && !consoleShown" in screen, "内屏开关打开才保留时间信号")
check("userInterfaceIdiom == .phone && !DYDuoMetrics.isDuoHardware && v.width > v.height" in screen, "直板机横屏藏状态栏，Duo 和 iPad 不受影响")
check('Toggle("内屏显示时间信号", isOn: $innerStatus)' in mine, "设置里有内屏开关")
check('Toggle("灵动岛进度圈", isOn: $cameraRing)' in mine, "设置里能关")
check(".allowsHitTesting(false)" in ring, "进度圈不挡手势")
sys.exit(1 if fail else 0)
