#!/usr/bin/env python3
"""「更多」面板自定义显示 + 画中画开关：真跑勾选规则，再查接线。"""
import re, subprocess, tempfile, unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
read = lambda n: (ROOT / "DouDuo" / n).read_text()
MENU, FEED, CHROME = read("DYMoreMenu.swift"), read("DouyinFeedView.swift"), read("DYConceptChrome.swift")
FIT = read("DYVideoFit.swift")


class Prefs(unittest.TestCase):
    def test_rules(self):
        body = MENU[MENU.index("enum DYMoreMenuPrefs {"):MENU.index("/// 从「更多」里改了设置")]
        checks = """
import Foundation
typealias P = DYMoreMenuPrefs
precondition(P.isShown("a", raw: "", byDefault: true) && !P.isShown("x", raw: "", byDefault: false))
var raw = P.setting("a", shown: false, raw: "", byDefault: true)
raw = P.setting("x", shown: true, raw: raw, byDefault: false)
precondition(!P.isShown("a", raw: raw, byDefault: true) && P.isShown("x", raw: raw, byDefault: false))
precondition(P.isShown("b", raw: raw, byDefault: true), "没改过的按默认")
raw = P.setting("a", shown: true, raw: raw, byDefault: true)
raw = P.setting("x", shown: false, raw: raw, byDefault: false)
precondition(raw.isEmpty, "改回默认不留记录")
precondition(P.setting(P.locked, shown: false, raw: "", byDefault: true).isEmpty)
precondition(P.isShown(P.locked, raw: "-" + P.locked, byDefault: true), "设置藏不掉")
let speed = P.setting("douyin.concept.speed", shown: false, raw: "", byDefault: true)
precondition(!P.isShown("douyin.quick.speed", raw: speed, byDefault: true), "各界面的倍速算同一项")
precondition(P.decode(",-,+,junk").isEmpty)
print("PASS")
"""
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "main.swift"
            f.write_text(body + checks)
            r = subprocess.run(["swift", str(f)], text=True, capture_output=True, timeout=120)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_fill_alias_matches(self):
        fit = re.search(r'moreIdentifier\s*=\s*"([^"]+)"', FIT).group(1)
        self.assertIn(f'"douyin.live.more.fill": "{fit}"', MENU)

    def test_every_button_is_listed(self):
        opts = MENU[MENU.index("static var buttons"):MENU.index("private struct Extra")]
        alias = dict(re.findall(r'"([^"]+)": "([^"]+)"', MENU[MENU.index("static let aliases"):MENU.index("static func canonical")]))
        for start in ("private var conceptRailMoreItems:", "private var conceptMoreItems:", "private var moreItems:"):
            i = FEED.index(start)
            for lit in re.findall(r'DYConceptMoreItem\(id: "([^"]+)"', FEED[i:FEED.index("\n    }\n", i)]):
                if lit != "douyin.settings":
                    self.assertIn(f'"{alias.get(lit, lit)}"', opts, f"{lit} 没进设置列表")

    def test_wiring(self):
        self.assertEqual(FEED.count("return DYMoreMenu.arrange(out)"), 2)
        panel = CHROME[CHROME.index("private var panelItems"):CHROME.index("private var unreadText")]
        self.assertEqual(panel.count("DYMoreMenu.arrange("), 2)
        slot = CHROME[CHROME.index("private func slotEntry"):CHROME.index("private var panelItems")]
        self.assertNotIn("arrange", slot, "放在导航胶囊上的按钮不受「更多」隐藏影响")
        self.assertIn("DYMoreMenuScreen()", read("DYSettingsScreen.swift"))


class PiPSwitch(unittest.TestCase):
    def test_switch_only(self):
        """「画中画」只是「退出 App 自动进小窗」的开关，跟设置页同一个值，点了不当场开小窗"""
        parts = FEED.split('DYConceptMoreItem(id: "douyin.quick.pip"')[1:]
        self.assertEqual(len(parts), 3)
        for x in parts:
            self.assertRegex(x[:220], r"isOn: (conceptAutoPiP|autoPiP), closes: false\) \{ \1\.toggle\(\) \}")
        self.assertEqual(FEED.count("@AppStorage(DYAutoPiP.storageKey)"), 3)
        self.assertIn("@AppStorage(DYAutoPiP.storageKey)", read("DYSettingsScreen.swift"))
        self.assertNotIn("DYAutoPiP.storageKey", MENU, "别再加一个重复的开关")


if __name__ == "__main__":
    unittest.main()
