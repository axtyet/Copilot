#!/usr/bin/env python3
"""倍速按钮只改当前这条并在滑走后恢复；默认静音时按音量键解除静音。"""
from pathlib import Path
import re

root = Path(__file__).resolve().parents[1]
player = (root / "DouDuo/ShortVideoPlayer.swift").read_text()
mute = (root / "DouDuo/DYSeenHistory.swift").read_text()

assert "@State private var rateOverride: Double?" in player, "要有只管当前这条的倍速覆盖值"
assert "if let rateOverride { return rateOverride }" in player, "实际倍速要优先读覆盖值"
assert "[0.75, 1.0, 1.25, 1.5, 2.0]" in player, "循环档位与设置里的倍速一致"
assert 'accessibilityIdentifier("douyin.speedButton")' in player, "界面上要有倍速按钮"
assert "lockedBoost || rateOverride != nil {" in player, "倍速按钮只在长按下滑锁定后（或已点过切速）显示"
assert "let now = effectiveRate" in player and "Label(rateText(effectiveRate)" in player, "锁定后按钮显示 2×，从 2× 往下一档切"
assert re.search(r"if !active \{ lockedBoost = false; rateOverride = nil", player), "滑走要恢复默认倍速"
assert re.search(r"\.onChange\(of: playbackRate\) \{ _, newRate in.*?rateOverride = nil", player, re.S), "设置里改倍速要清掉本条覆盖"
assert re.search(r"\.onChange\(of: rateOverride\).*?applyRate\(", player, re.S), "按钮切速要立刻生效"

assert "observe(\\.outputVolume" in mute, "要监听系统音量变化"
body = mute.split("watchVolumeKeys() {", 1)[1]
assert "d.bool(forKey: key), d.bool(forKey: mutedKey)" in body, "只在默认静音开着且当前静音时才解除"
assert "d.set(false, forKey: mutedKey)" in body, "音量键要解除静音"
assert "routeChangeNotification" in body, "换路由引起的音量跳变不算按键"
assert "watchVolumeKeys()" in mute.split("static func apply()", 1)[1].split("private static func watchVolumeKeys", 1)[0], "启动时要挂上监听"
print("PASS speed button cycles per video; volume keys unmute launch-muted")
