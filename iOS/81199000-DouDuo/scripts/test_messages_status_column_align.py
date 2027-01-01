#!/usr/bin/env python3
"""概念模式信息页：分类胶囊和导航胶囊都要对齐系统时间 / 电池列，条件与首页一致。不联网、不编译。"""
from pathlib import Path
import sys
root = Path(__file__).resolve().parents[1] / "DouDuo"
msg = (root / "DouyinMessages.swift").read_text()
feed = (root / "DouyinFeedView.swift").read_text()
dock = feed[feed.index("private func messagesNavDock("):]
dock = dock[:dock.index("@AppStorage(\"douyin_muted_v1\")")]
ok = all([
    "!conceptCapsuleLeft && DYDuoMetrics.isDuoHardware && (hingeClosed ? alignOuter : alignInner)" in msg,
    'DYStatusColumnAlign(enabled: alignsConceptToStatusColumn, tag: "msgRail")' in msg,
    'DYStatusColumnAlign(enabled: alignsConceptToStatusColumn, tag: "msgNav")' in dock,
])
print(("PASS" if ok else "FAIL") + " 信息页胶囊对齐系统时间 / 电池列")
sys.exit(0 if ok else 1)
