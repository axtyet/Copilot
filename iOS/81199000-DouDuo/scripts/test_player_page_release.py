#!/usr/bin/env python3
"""视频页拆掉后播放器必须能释放 + 剪贴板链接先问再播。

背景：PlayerPage 把捕获整页的闭包交给常驻对象（无缝音频、画中画、PageLife），拆页不清 →
引用环，划走的每一页 AVPlayer 都放不掉；每个 AVPlayer 带一条系统静音监听，几百个一起
问系统音量时把主线程拖死（看门狗杀进程）。剪贴板视频也曾回前台直接弹出播放、关掉不硬停。

Run: python3 scripts/test_player_page_release.py -v
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SEAM = (ROOT / "DouDuo/SeamlessAudioPlayer.swift").read_text()
PIP = (ROOT / "DouDuo/DYPictureInPicture.swift").read_text()
PAGE = (ROOT / "DouDuo/ShortVideoPlayer.swift").read_text()
SHARE = (ROOT / "DouDuo/DYShareLink.swift").read_text()


def body(src: str, signature: str) -> str:
    i = src.index(signature)
    j = src.index("{", i)
    depth = 0
    for k in range(j, len(src)):
        if src[k] == "{":
            depth += 1
        elif src[k] == "}":
            depth -= 1
            if depth == 0:
                return src[j:k + 1]
    raise AssertionError(signature)


class PlayerReleaseTests(unittest.TestCase):
    def test_seamless_reset_drops_page_callback(self):
        self.assertIn("onBackgroundEnded = nil", body(SEAM, "func reset()"),
                      "reset 要清掉捕获整页的 onBackgroundEnded，否则播放器放不掉")

    def test_pip_invalidate_drops_page_callbacks(self):
        b = body(PIP, "func invalidate()")
        self.assertIn("onBackgroundClose = nil", b)
        self.assertIn("onUnavailable = nil", b)

    def test_page_disappear_breaks_cycles(self):
        i = PAGE.index("DDPlayback.shared.unregister(playbackID)")
        tail = PAGE[i:i + 600]
        self.assertIn("pageLife.onEnded = nil", tail)
        self.assertIn("seamAudio.onBackgroundEnded = nil", tail,
                      "teardown 走还给预热池分支时不 reset，onDisappear 要兜底断环")


class ClipboardAskTests(unittest.TestCase):
    def test_clipboard_asks_before_open(self):
        handle = body(SHARE, "private func handle(_ text: String)")
        self.assertNotRegex(handle, r"\bopen\(", "剪贴板链接不许直接打开，要先弹框问")
        self.assertIn("ask(", handle)
        self.assertIn("text != handledText", handle, "同一条只问一次")
        self.assertIn("presentConfirm(", SHARE)

    def test_shared_video_hard_stops_on_dismiss(self):
        opener = body(SHARE, "private func open(_ id: String) async")
        self.assertRegex(opener, r"DYListPlayer\([^)]*hardStopOnDismiss: true",
                         "剪贴板弹出的播放页关掉要硬停，同私信分享")


if __name__ == "__main__":
    unittest.main()
