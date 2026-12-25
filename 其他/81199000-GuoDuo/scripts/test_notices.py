#!/usr/bin/env python3
"""统一通知（ODNotices.swift）：解析、按 App / 版本过滤、版本比较；设置入口和根视图挂点。

Run: python3 scripts/test_notices.py
"""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = next(ROOT.rglob("ODNotices.swift"))
APP_ID = "douduo" if "DouDuo" in str(SRC) else "guoduo"

MAIN = r'''
import Foundation
func check(_ ok: Bool, _ name: String) { if !ok { print("FAIL " + name); exit(1) } }
let json = """
{"notices":[
 {"id":"a","title":"全体","body":"大家好"},
 {"id":"b","title":"只给抖多","body":"x","apps":["douduo"]},
 {"id":"c","title":"只给果多旧版","body":"x","apps":["guoduo"],"versions":{"guoduo":"<1.3.0"}},
 {"id":"d","title":"不弹","body":"x","popup":false,"url":"https://v.douyin.com/abc/","action":"看视频"},
 {"id":"e","title":"抖多 2.x","body":"x","versions":{"douduo":">=2.0.0 <3.0.0"}}
]}
""".data(using: .utf8)!
let all = ODNoticeStore.parse(json)
check(all.count == 5, "解析 5 条")
check(all[3].popup == false && all[3].link?.host == "v.douyin.com" && all[3].action == "看视频", "字段")
check(ODNoticeStore.parse("坏的".data(using: .utf8)!).isEmpty, "坏 JSON 不崩")
func ids(_ app: String, _ v: String) -> String { all.filter { ODNoticeStore.applies($0, app: app, version: v) }.map(\.id).joined() }
check(ids("douduo", "2.3.0") == "abde", "抖多 2.3.0 看到 a b d e，实际 " + ids("douduo", "2.3.0"))
check(ids("douduo", "3.0.0") == "abd", "抖多 3.0 不看 e")
check(ids("guoduo", "1.2.0") == "acde", "果多 1.2.0 看到旧版专属 c（e 只限抖多版本）")
check(ids("guoduo", "1.3.0") == "ade", "果多 1.3.0 不看 c")
check(ODNoticeStore.compare("1.10.0", "1.9.9") == 1 && ODNoticeStore.compare("v2.3", "2.3.0") == 0, "版本比较")
check(ODNoticeStore.matches(nil, "1.0") && ODNoticeStore.matches("", "1.0"), "空规则 = 全部")
print("notices passed")
'''


def logic():
    src = SRC.read_text(encoding="utf-8")
    # 只编模型 + 解析逻辑（不带 SwiftUI 视图）
    cut = src.index("/// 挂在根视图上")
    with tempfile.TemporaryDirectory(prefix="od-notice-") as tmp:
        lib = Path(tmp) / "lib.swift"
        lib.write_text(src[:cut])
        main = Path(tmp) / "main.swift"
        main.write_text(MAIN)
        exe = Path(tmp) / "t"
        b = subprocess.run(["xcrun", "-sdk", "iphonesimulator", "swiftc", "-target", "arm64-apple-ios17.0-simulator",
                            "-typecheck", str(lib), str(main)], capture_output=True, text=True)
        assert b.returncode == 0, b.stderr[-1500:]
        # 真正跑：macOS 上编（UIKit 部分用不到，替换掉）
        lib.write_text(src[:cut].replace("import UIKit", "").replace("UIApplication.shared.open(u)", "_ = u"))
        b = subprocess.run(["swiftc", str(lib), str(main), "-o", str(exe)], capture_output=True, text=True)
        assert b.returncode == 0, b.stderr[-1500:]
        r = subprocess.run([str(exe)], capture_output=True, text=True)
        assert "passed" in r.stdout, r.stdout + r.stderr


def wiring():
    src = SRC.read_text(encoding="utf-8")
    assert f'static let app = "{APP_ID}"' in src, "通知里的 App 名"
    assert "dl.oneduo.app/oneduo/notices.json" in src, "统一通知地址"
    swift = "\n".join(p.read_text(encoding="utf-8") for p in SRC.parent.parent.rglob("*.swift") if p != SRC)
    assert ".modifier(ODNoticeHost(" in swift, "根视图挂上通知弹窗"
    assert "ODNoticesScreen(" in swift, "设置里有通知入口"
    assert re.search(r"notices\.unread", swift), "设置入口显示未读数"


if __name__ == "__main__":
    logic()
    wiring()
    print("test_notices OK")
