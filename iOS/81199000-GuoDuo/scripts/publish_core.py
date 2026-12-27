#!/usr/bin/env python3
"""发布 JS 取源核心热更新（不发新 App）：签名 hgcore.js，传到 dl.oneduo.app/guoduo/core/。

  python3 scripts/publish_core.py --dry-run          # 只生成 + 本地验签，不上传
  python3 scripts/publish_core.py                    # 上传（version 自动 = 线上 + 1）
  python3 scripts/publish_core.py --min-build 46     # 脚本依赖新原生接口时，挡住老 App
  python3 scripts/publish_core.py --max-build 47     # 某版 App 已自带更新核心后，不再给它推

签名：Ed25519，私钥 ~/.config/oneduo/guoduo_core_ed25519.pem（不入库），公钥写死在 HGCoreUpdater.swift。
签名内容 = "version|minBuild|maxBuild|sha256"，和 App 端 signatureOK() 一致。
上传凭据同 sync_r2.py（~/.config/oneduo/cf_token / cf_account）。
"""
import argparse
import base64
import hashlib
import json
import pathlib
import re
import subprocess
import sys
import urllib.request

from cryptography.hazmat.primitives import serialization

ROOT = pathlib.Path(__file__).absolute().parents[1]
JS = ROOT / "HongGuo/Resources/hgcore.js"
KEY = pathlib.Path.home() / ".config/oneduo/guoduo_core_ed25519.pem"
PUBLIC = "https://dl.oneduo.app"
PREFIX = "guoduo/core"
SWIFT = ROOT / "HongGuo/Core/HGCoreUpdater.swift"


def current_build():
    m = re.search(r'CURRENT_PROJECT_VERSION:\s*"?(\d+)', (ROOT / "project.yml").read_text())
    return int(m.group(1))


def remote_version():
    try:
        req = urllib.request.Request(f"{PUBLIC}/{PREFIX}/manifest.json", headers={"User-Agent": "GuoDuo-core/1", "Cache-Control": "no-cache"})
        with urllib.request.urlopen(req, timeout=20) as r:
            return int(json.loads(r.read())["version"])
    except Exception:  # noqa: BLE001  线上还没有清单
        return 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--min-build", type=int, default=None, help="默认 = 当前 project.yml 的 build")
    ap.add_argument("--max-build", type=int, default=None)
    ap.add_argument("--version", type=int, default=None)
    ap.add_argument("--notes", default="")
    ap.add_argument("--no-build", action="store_true", help="不重新打包 hgcore.js")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args()

    if not a.no_build:
        subprocess.run(["node", "build.cjs"], cwd=ROOT / "core", check=True)
    js = JS.read_bytes()
    sha = hashlib.sha256(js).hexdigest()
    version = a.version or remote_version() + 1
    min_build = a.min_build if a.min_build is not None else current_build()
    max_build = a.max_build
    payload = f"{version}|{min_build}|{'' if max_build is None else max_build}|{sha}".encode()

    key = serialization.load_pem_private_key(KEY.read_bytes(), password=None)
    sig = key.sign(payload)
    pub = base64.b64encode(key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)).decode()
    if pub not in SWIFT.read_text():
        sys.exit(f"❌ 私钥对应的公钥 {pub} 不在 HGCoreUpdater.swift 里，App 会验签失败")
    key.public_key().verify(sig, payload)

    name = f"hgcore-{version}.js"
    manifest = {"version": version, "minBuild": min_build, "maxBuild": max_build, "sha256": sha,
                "url": f"{PUBLIC}/{PREFIX}/{name}", "sig": base64.b64encode(sig).decode(), "notes": a.notes}
    print(json.dumps(manifest, ensure_ascii=False, indent=1))
    if a.dry_run:
        print(f"（dry-run）{len(js):,} B，签名本地验过，没上传")
        return

    sys.path.insert(0, str(ROOT / "scripts"))
    import sync_r2  # noqa: E402  复用凭据和上传

    sync_r2.put(f"{PREFIX}/{name}", js, "application/javascript", cache="public, max-age=31536000, immutable")
    sync_r2.put(f"{PREFIX}/manifest.json", json.dumps(manifest).encode(), "application/json", cache="no-cache")
    req = urllib.request.Request(f"{PUBLIC}/{PREFIX}/manifest.json?t={version}", headers={"User-Agent": "GuoDuo-core/1"})
    with urllib.request.urlopen(req, timeout=20) as r:
        got = json.loads(r.read())
    print("✅ 线上清单 v%s" % got["version"] if got["version"] == version else f"❌ 线上还是 v{got['version']}")
    if got["version"] == version:
        # 这份源码打进下一个 App 后，自带核心就已经含到 v{version}：写进 project.yml，App 不再用 ≤ 它的热更
        yml = ROOT / "project.yml"
        text, n = re.subn(r'(HGCoreHotBase:\s*)"\d+"', lambda m: f'{m.group(1)}"{version}"', yml.read_text())
        if n:
            yml.write_text(text)
            print(f"project.yml HGCoreHotBase → {version}（记得提交）")


if __name__ == "__main__":
    main()
