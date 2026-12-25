#!/usr/bin/env python3
"""果多两处播放修复：
1) 画中画：小窗里切集不弹播放键（集尾不自动暂停、切集前不先暂停），整季放完自己停；
2) 横屏按钮：播放页「更多」里的横屏 / 竖屏 Duo 也显示；Duo 点横屏锁定、点竖屏解锁，离开播放页自动解锁。
"""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
pip = (root / "HongGuo/Player/DYPictureInPicture.swift").read_text()
ep = (root / "HongGuo/Player/HGEpisodePlayer.swift").read_text()
screen = (root / "HongGuo/Player/HGPlayerScreen.swift").read_text()
app = (root / "HongGuo/App/HongGuoApp.swift").read_text()
fail = 0
def check(ok, msg):
    global fail
    print(("PASS " if ok else "FAIL ") + msg); fail += 0 if ok else 1

start = pip.split("func pictureInPictureControllerDidStartPictureInPicture", 1)[1][:600]
check("actionAtItemEnd = .none" in start, "小窗一开：集尾不自动暂停（暂停会亮播放键）")
stop = pip.split("func pictureInPictureControllerDidStopPictureInPicture", 1)[1][:500]
check("actionAtItemEnd = .pause" in stop, "小窗关掉：恢复集尾暂停")
adopt = ep.split("private func adoptIntoCurrent(_ s: Slot) {", 1)[1][:300]
check("if !(pip.active || pip.starting) { player.pause() }" in adopt, "小窗中切集（预备好的）不先暂停")
check(ep.count("if !(pip.active || pip.starting) { player.pause() }") >= 2, "小窗中切集（现装片源）不先暂停")
end = ep.split(".AVPlayerItemDidPlayToEndTime", 1)[1][:900]
check("if self.pip.active || self.pip.starting { self.player.pause() }" in end, "整季放完在小窗里自己停")

more = screen.split('id: "hg.more.rotate"', 1)[0][-500:]
check("isDuoHardware" not in more, "Duo 上也显示横屏 / 竖屏按钮")
check("static var manualMask: UIInterfaceOrientationMask?" in screen, "Duo 手动横屏用单独的锁定")
setori = screen.split("private func setOrientation(landscape on: Bool) {", 1)[1][:400]
check("HGOrientation.manualMask = on ? .landscape : nil" in setori, "Duo：点横屏锁定、点竖屏解锁")
gone = screen.split("static func playerDisappeared()", 1)[1][:600]
check("manualMask = nil" in gone, "离开播放页自动解锁")
check(app.index("HGOrientation.frozenMask") < app.index("HGOrientation.manualMask") < app.index("return [.portrait, .landscapeLeft, .landscapeRight]"),
      "方向优先级：触控板冻结 > 手动横屏 > 跟重力感应")
print(f"checks failed={fail}")
sys.exit(1 if fail else 0)
