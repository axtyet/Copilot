#!/usr/bin/env python3
"""缓存上限：设置项、统计范围、超限回收、定期检查都接上了。"""
import re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
read = lambda p: (ROOT / p).read_text()
limit = read("DouDuo/DYCacheLimit.swift")
screen = read("DouDuo/DYStorageScreen.swift")
cache = read("DouDuo/DouyinVideoCache.swift")
files = read("DouDuo/DYStorageFiles.swift")
stream = read("DouDuo/DYStreamCache.swift")
app = read("DouDuo/DouDuoApp.swift")
fails = []

def check(cond, msg):
    if not cond: fails.append(msg)

check("static let options = [512, 1024, 2048, 5120, 10240, 0]" in limit, "上限档位含 512MB 和不限制(0)")
check("static let defaultMB = 1024" in limit, "默认上限 1 GB")
check("DYCacheLimit.trimOnBackground()" in app, "进后台顺手回收")
check("static let keepBytes: Int64 = 150 * 1024 * 1024" in stream, "边下边播半截文件最多 150MB")
check('Picker("缓存上限"' in screen and "DYCacheLimit.key" in screen, "储存空间页有缓存上限选项")
check("DYCacheLimit.enforce()" in screen, "改上限后立即回收")
check("DYCacheLimit.startMonitoring()" in app, "启动后定期检查")
check("static var maxBytes: Int { DYCacheLimit.videoBytes }" in cache, "视频缓存体积上限跟随设置")
check("func shrink(freeing" in cache, "视频缓存可按需回收")
check("func cacheBytes(" in files and "case .video, .images, .web" in files, "统计只含视频/图片/网页，不含离线视频")
check("func trim(keepBytes budget" in stream, "边下边播半截文件可按预算回收")
if fails:
    print("\n".join("FAIL " + f for f in fails)); sys.exit(1)
print("ok")
