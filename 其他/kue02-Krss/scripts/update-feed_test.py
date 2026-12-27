#!/usr/bin/env python3
"""update-feed.py 脚本侧测例：通道过滤、预发布/草稿标记、API 失败时本地 manifest 资产兜底。"""

import importlib.util
import json
import os
import tempfile
import unittest

_HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("update_feed", os.path.join(_HERE, "update-feed.py"))
uf = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(uf)


class TestChannelFilter(unittest.TestCase):
    def test_stable_filters_prerelease_and_draft(self):
        cases = [
            ({"draft": False, "prerelease": False, "tag_name": "v1.4.7"}, True),
            ({"draft": False, "prerelease": True, "tag_name": "v1.4.9"}, False),
            ({"draft": True, "prerelease": False, "tag_name": "v1.4.8"}, False),
        ]
        for raw, want in cases:
            self.assertEqual(uf.release_matches_channel(raw, "stable"), want, raw)

    def test_stable_filters_dev_morphology_without_flag(self):
        # prerelease 标记缺失/为 false，但版本号带预发布后缀（-dev / -alpha）也不得进 stable。
        cases = [
            ({"draft": False, "prerelease": False, "tag_name": "v1.4.9-dev.1"}, False),
            ({"draft": False, "prerelease": False, "tag_name": "1.4.9-dev.46+def5678"}, False),
            ({"draft": False, "prerelease": False, "tag_name": "v1.5.0-alpha.1"}, False),
            ({"draft": False, "prerelease": True, "tag_name": "v1.4.9-dev.1"}, False),
        ]
        for raw, want in cases:
            self.assertEqual(uf.release_matches_channel(raw, "stable"), want, raw)

    def test_stable_filters_prerelease_morphology_aligned_with_backend(self):
        # 与后端 selfupdate.IsPrerelease 同口径：大写 V 前缀、非语义化 dash tag 同样算预发布。
        cases = [
            ({"draft": False, "prerelease": False, "tag_name": "V1.0.0-alpha.1"}, False),
            ({"draft": False, "prerelease": False, "tag_name": "release-1.0"}, False),
            ({"draft": False, "prerelease": False, "tag_name": "1.0.0-RC.1"}, False),
            # 正式形态 / 四段历史版本 / 仅构建元数据里带 dash，都留在 stable。
            ({"draft": False, "prerelease": False, "tag_name": "v1.0.0"}, True),
            ({"draft": False, "prerelease": False, "tag_name": "1.1.9.1"}, True),
            ({"draft": False, "prerelease": False, "tag_name": "1.0.0+build-1"}, True),
            ({"draft": False, "prerelease": False, "tag_name": "1.0.0+build-123"}, True),
        ]
        for raw, want in cases:
            self.assertEqual(uf.release_matches_channel(raw, "stable"), want, raw)

    def test_dev_filters_dev_prerelease(self):
        self.assertTrue(uf.release_matches_channel(
            {"draft": False, "prerelease": True, "tag_name": "v1.4.8-dev.46+def5678"}, "dev"))
        # 稳定正式版不进 dev feed
        self.assertFalse(uf.release_matches_channel(
            {"draft": False, "prerelease": False, "tag_name": "v1.4.7"}, "dev"))
        # 草稿即使是 dev 形态也不收
        self.assertFalse(uf.release_matches_channel(
            {"draft": True, "prerelease": True, "tag_name": "v1.4.8-dev.1"}, "dev"))

    def test_snapshot_carries_flags(self):
        snap = uf.snapshot_release({
            "tag_name": "v1.4.9", "draft": False, "prerelease": True, "assets": [],
        })
        self.assertTrue(snap["prerelease"])
        self.assertFalse(snap["draft"])


class TestIsPrerelease(unittest.TestCase):
    def test_table_aligned_with_backend(self):
        cases = [
            ("1.4.8-dev.46+def", True),
            ("1.5.0-alpha.1", True),
            ("1.0.0-RC.1", True),
            ("V1.0.0-alpha.1", True),
            ("release-1.0", True),
            ("v1.0.0", False),
            ("1.1.9.1", False),
            ("1.0.0+build-1", False),
            ("1.0.0+build-123", False),
            ("", False),
            ("1.0.0-", False),
            # 怪输入：开头多 v/V 前缀，剥离口径与后端 NormalizeVersion（先剥 v 再剥 V）一致。
            ("vv1.0.0", False),
            ("vv1.0.0-alpha.1", True),
            ("VV1.0.0-alpha.1", True),
            ("Vv1.0.0", False),
            ("vvv1.0.0-alpha.1", True),
            ("vV1.0.0-alpha.1", True),
            ("Vv1.0.0-alpha.1", True),
        ]
        for tag, want in cases:
            self.assertEqual(uf.is_prerelease(tag), want, tag)


class TestFallbackLatestAssets(unittest.TestCase):
    def test_local_manifest_assets_fill_download_urls(self):
        manifest = {
            "channel": "stable",
            "version": "1.4.7",
            "commit": "abc1234",
            "builtAt": "2026-12-26T03:00:00Z",
            "schemaVersion": 1,
            "assets": [{
                "arch": "amd64",
                "name": "krss-1.4.7-linux-amd64.tar.gz",
                "size": 10,
                "sha256": "a" * 64,
            }],
        }
        with tempfile.TemporaryDirectory() as d:
            manifest_path = os.path.join(d, "manifest.json")
            with open(manifest_path, "w", encoding="utf-8") as f:
                json.dump(manifest, f)
            output = os.path.join(d, "stable.json")

            os.environ.update({
                "FEED_CHANNEL": "stable",
                "REPO": "kue02/krss",
                "TAG": "v1.4.7",
                "VERSION": "1.4.7",
                "COMMIT": "abc1234",
                "BUILT_AT": "2026-12-26T03:00:00Z",
                "MANIFEST_PATH": manifest_path,
                "OUTPUT": output,
            })
            # API 列表为空（离线/该 tag 未出现）：latest 必须用本地 manifest 资产兜底。
            orig_fetch = uf.fetch_releases
            uf.fetch_releases = lambda api, repo, token: []
            try:
                self.assertEqual(uf.main(), 0)
            finally:
                uf.fetch_releases = orig_fetch

            with open(output, "r", encoding="utf-8") as f:
                doc = json.load(f)

        latest = doc["latest"]
        self.assertEqual("v1.4.7", latest["tag"])
        self.assertFalse(latest["prerelease"])
        self.assertEqual(1, len(latest["assets"]))
        self.assertEqual(
            "https://github.com/kue02/krss/releases/download/v1.4.7/krss-1.4.7-linux-amd64.tar.gz",
            latest["assets"][0]["url"],
        )
        self.assertEqual(manifest["assets"][0]["sha256"], latest["assets"][0]["sha256"])


if __name__ == "__main__":
    unittest.main()
