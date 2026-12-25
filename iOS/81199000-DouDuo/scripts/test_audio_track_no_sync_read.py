#!/usr/bin/env python3
"""原生音轨开关不许读 AVPlayerItemTrack.isEnabled。

读 isEnabled 要同步问系统媒体服务，系统一忙主线程就干等。
3.0.5 真机 hang：enableAudioTracks -> isEnabled -> itemasync_CopyTrackProperty，主线程卡 2.3 秒。
开关状态由 DDAudioStream 自己记账（audioTracksEnabled），只写不读。
"""
import re, pathlib, unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent / "DouDuo"


class AudioTrackNoSyncRead(unittest.TestCase):
    def test_no_isEnabled_read_on_item_tracks(self):
        bad = []
        for f in ROOT.glob("*.swift"):
            for n, line in enumerate(f.read_text(encoding="utf-8").splitlines(), 1):
                code = line.split("//", 1)[0]
                # 写（t.isEnabled = x）允许；读（&& $0.isEnabled / !t.isEnabled / filter(\.isEnabled)）不许
                if re.search(r"(\$0|\bt)\.isEnabled(?!\s*=[^=])", code) or "\\.isEnabled" in code:
                    if "Recognizer" in code or "Command" in code:
                        continue
                    bad.append(f"{f.name}:{n}: {line.strip()}")
        self.assertEqual(bad, [], "读了音轨 isEnabled（会同步卡主线程）:\n" + "\n".join(bad))

    def test_enable_disable_use_own_ledger(self):
        s = (ROOT / "SeamlessAudioPlayer.swift").read_text(encoding="utf-8")
        self.assertIn("static func audioTracksEnabled(on item: AVPlayerItem?)", s)
        self.assertIn("private static func setAudioTracks(on item: AVPlayerItem, enabled: Bool)", s)
        self.assertIn("static func enableAudioTracks(on item: AVPlayerItem) { setAudioTracks(on: item, enabled: true) }", s)

    def test_floor_probe_uses_ledger(self):
        s = (ROOT / "ShortVideoPlayer.swift").read_text(encoding="utf-8")
        self.assertIn("DDAudioStream.audioTracksEnabled(on: p.currentItem)", s)


if __name__ == "__main__":
    unittest.main()
