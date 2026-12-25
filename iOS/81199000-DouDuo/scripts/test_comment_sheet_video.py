#!/usr/bin/env python3
"""普通竖屏手机打开评论（底部面板）：横屏视频要移到面板上方，不被盖住。"""
from pathlib import Path
import re
root = Path(__file__).resolve().parents[1]
duo = (root / 'DouDuo/DouyinDuoLayout.swift').read_text()
stage = (root / 'DouDuo/DYCommentStage.swift').read_text()

fn = re.search(r'static func sheetVideoFrame\(.*?\n    }\n', duo, re.S).group()
assert 'applies(to: aweme, enabled: true)' in fn, '只对横屏视频生效'
assert 'foldIsActive' in fn and 'legacyWideMin' in fn, '折叠/宽屏不走这条'
assert 'bottom * 0.38' in fn, '落点区域要和底部面板上沿(38%)一致'

# 面板高度是 62%，视频区域上沿 = 面板上沿，两处比例要对得上
assert re.search(r'case \.comments: min\(geo\.size\.height, \(geo\.size\.height \+ geo\.safeAreaInsets\.bottom\) \* 0\.62\)', duo)

# 两个评论入口都把面板落点交给 overlay，环境值由 overlay 统一下发
assert duo.count('sheetVideoFrame: DYInlineCommentPlacement.sheetVideoFrame(') == 1
assert stage.count('sheetVideoFrame: DYInlineCommentPlacement.sheetVideoFrame(') == 1
assert 'placement?.videoFrame ?? sheetVideoFrame' in duo
print('PASS comment sheet video placement')
