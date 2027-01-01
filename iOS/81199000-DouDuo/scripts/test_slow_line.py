#!/usr/bin/env python3
"""境外个别 CDN 节点首字节很快、之后每秒只给十几 KB（公开议题 #90 的日志）：
正在看的视频要换新连接续下；网速够用、快下完、刚换过时都不能换。"""
import pathlib, subprocess, sys, tempfile
R = pathlib.Path(__file__).resolve().parent.parent / "DouDuo"
s = (R / "DYStreamCache.swift").read_text()
fails = []
def check(ok, msg):
    print(("PASS " if ok else "FAIL ") + msg)
    if not ok: fails.append(msg)

dl = s[s.index("    private func download("):s.index("/// 用 dataTask + delegate")]
sl = dl[dl.index("if knownTotal != nil, http.statusCode == 206"):dl.index('["dd.revive": true])')]
check("isCurrent(e.id)" in sl, "只对正在看的视频换")
check(sl.index("switchLine(e)") < sl.index("try flush()"), "换之前先把收到的写盘并喂给播放器，续下不缺不重")
sw = s[s.index("    private func switchLine("):][:1300]
check("makeSession(fresh: true)" in sw and "e.resolved = nil" in sw, "换新会话并重新取地址")
check("asyncAfter" in sw and "finishTasksAndInvalidate" in sw, "旧会话延后作废")

fw = s[s.index("    func fillWhole("):s.index("    func resourceLoader(")]
check(fw.count("if DYChunkStream.isRevive(error) { continue }") == 2, "预下载碰上换线路接着补，不记成下载失败")

MAIN = r"""
import Foundation
func check(_ c: Bool, _ m: String) { if !c { print("FAIL", m); exit(1) } }
typealias P = DYStreamPlan
let KB: Int64 = 1024, need = 250.0 * 1024
check(P.lineTooSlow(received: 40 * KB, remaining: 984 * KB, elapsed: 3.1, bytesPerSecond: need), "13KB/s 要换")
check(!P.lineTooSlow(received: 20 * KB, remaining: 1004 * KB, elapsed: 1.5, bytesPerSecond: need), "刚开始不判")
check(!P.lineTooSlow(received: 900 * KB, remaining: 124 * KB, elapsed: 3.1, bytesPerSecond: need), "跟得上播放不换")
check(!P.lineTooSlow(received: 600 * KB, remaining: 200 * KB, elapsed: 4, bytesPerSecond: need), "快下完不换")
check(!P.lineTooSlow(received: 1500 * KB, remaining: 2000 * KB, elapsed: 4, bytesPerSecond: 900 * 1024), "高码率但速度正常不换")
check(P.maySwitchLine(switches: 0, sinceLast: 999), "首次可换")
check(!P.maySwitchLine(switches: 1, sinceLast: 5), "刚换过不换")
check(!P.maySwitchLine(switches: P.lineSwitchMax, sinceLast: 999), "次数用完不换")
print("PASS 慢线路判断")
"""
with tempfile.TemporaryDirectory() as d:
    d = pathlib.Path(d); (d / "main.swift").write_text(MAIN)
    b = subprocess.run(["swiftc", str(R / "DYStreamPlan.swift"), str(d / "main.swift"), "-o", str(d / "t")], text=True, capture_output=True)
    if b.returncode: print(b.stderr[-1500:])
    o = subprocess.run([str(d / "t")], text=True, capture_output=True) if b.returncode == 0 else b
    print(o.stdout.strip()); check(o.returncode == 0, "判断逻辑真跑")
sys.exit(1 if fails else 0)
