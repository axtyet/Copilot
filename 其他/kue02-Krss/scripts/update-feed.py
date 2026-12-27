#!/usr/bin/env python3
"""构建更新 feed 快照 JSON（push 到 update-feed 分支的 stable.json / dev.json）。

由 release.yml（stable）与 docker-build.yml（dev）在发布后调用；后端优先拉这份静态 JSON，
完全不占 GitHub 匿名 API 配额。字段与后端 `feedDocument` / `feedRelease` 结构一一对应。

环境变量：
  FEED_CHANNEL   stable | dev
  REPO           owner/name（默认 kue02/krss）
  TAG            本次发布的 tag（latest 锚点）
  VERSION        版本号（缺省从 TAG 去 v 前缀）
  COMMIT         构建 commit（本地 manifest 缺省时兜底）
  BUILT_AT       构建时间（RFC3339，兜底）
  MANIFEST_PATH  本地 manifest.json 路径（嵌入 latest.manifest）
  NOTES_MD       本地说明 Markdown（API body 为空时兜底）
  GITHUB_API     GitHub API 根（默认 https://api.github.com）
  GITHUB_TOKEN   认证 token（CI 自动注入；匿名也可，只是配额低）
  OUTPUT         写出的 JSON 路径
"""

import json
import os
import re
import sys
import urllib.request
from datetime import datetime, timezone

ARCH_RE = re.compile(
    r"^krss-.+-(linux|windows|darwin)-(amd64|arm64|armhf|x86_64|x86)\.tar\.gz$"
)

# 版本化开发版 prerelease 的 tag 形态：v1.4.8-dev.45+56e15c1（v 前缀可有可无）。
DEV_TAG_RE = re.compile(r"^v?\d+\.\d+\.\d+-dev\.\d+(\+[0-9A-Za-z.-]+)?$")


def is_prerelease(tag: str) -> bool:
    """与后端 selfupdate.IsPrerelease 同口径：去首尾空白，剥开头 v/V 前缀，剥掉构建元数据 (+...)，
    带非空 '-' 后缀即预发布（如 1.4.8-dev.46+def、1.5.0-alpha.1、release-1.0）。
    注意：仅 '-' 后无后缀（1.0.0-）或 '-' 只出现在构建元数据里（1.0.0+build-1）都不算预发布。

    前缀剥离必须与后端 NormalizeVersion 对齐：先剥一个小写 v，再剥一个大写 V（两次 TrimPrefix），
    不能只剥一次首字符，否则 vv1.0.0 / Vv1.0.0 这类怪输入两边归一化结果不一致。
    """
    v = tag.strip()
    if v[:1] == "v":
        v = v[1:]
    if v[:1] == "V":
        v = v[1:]
    if "+" in v:
        v = v[: v.index("+")]
    if "-" not in v:
        return False
    return v.split("-", 1)[1] != ""


def env(name: str, default: str = "") -> str:
    return os.environ.get(name, default).strip()


def version_from_tag(tag: str) -> str:
    if tag.startswith("v"):
        return tag[1:]
    return tag


def release_matches_channel(raw: dict, channel: str) -> bool:
    """按通道过滤：stable 只收正式版（非草稿、非预发布，版本形态也不带预发布后缀）；
    dev 只收 -dev 预发布。"""
    if raw.get("draft"):
        return False
    tag_name = raw.get("tag_name", "")
    if channel == "dev":
        return bool(DEV_TAG_RE.match(tag_name)) and bool(raw.get("prerelease"))
    # 版本形态兜底：prerelease 标记缺失/为 false，但 tag 带预发布后缀（-dev / -alpha 等）也不进 stable。
    if is_prerelease(tag_name):
        return False
    return not bool(raw.get("prerelease"))


def fetch_releases(api: str, repo: str, token: str) -> list:
    url = f"{api}/repos/{repo}/releases?per_page=50"
    req = urllib.request.Request(url, headers={"Accept": "application/vnd.github+json"})
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(req, timeout=20) as resp:
        return json.loads(resp.read().decode("utf-8"))


def asset_arch(name: str) -> str:
    m = ARCH_RE.match(name)
    return m.group(2) if m else ""


def snapshot_release(raw: dict) -> dict:
    assets = []
    for a in raw.get("assets") or []:
        name = a.get("name", "")
        if name in ("manifest.json", "SHA256SUMS"):
            continue
        assets.append({
            "name": name,
            "url": a.get("browser_download_url", ""),
            "size": a.get("size", 0),
            "arch": asset_arch(name),
            "sha256": "",
        })
    tag = raw.get("tag_name", "")
    return {
        "tag": tag,
        "version": version_from_tag(tag),
        "name": raw.get("name", "") or version_from_tag(tag),
        "htmlUrl": raw.get("html_url", ""),
        "publishedAt": raw.get("published_at", ""),
        "notesMarkdown": raw.get("body") or "",
        "notesHtml": raw.get("body_html") or "",
        "prerelease": bool(raw.get("prerelease")),
        "draft": bool(raw.get("draft")),
        "manifest": None,
        "assets": assets,
    }


def main() -> int:
    channel = env("FEED_CHANNEL") or "stable"
    repo = env("REPO") or "kue02/krss"
    tag = env("TAG")
    version = env("VERSION") or version_from_tag(tag)
    commit = env("COMMIT")
    built_at = env("BUILT_AT") or datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    manifest_path = env("MANIFEST_PATH")
    notes_md = env("NOTES_MD")
    api = env("GITHUB_API") or "https://api.github.com"
    token = env("GITHUB_TOKEN")
    output = env("OUTPUT")
    if not output:
        print("OUTPUT env is required", file=sys.stderr)
        return 1

    local_manifest = None
    if manifest_path and os.path.isfile(manifest_path):
        with open(manifest_path, "r", encoding="utf-8") as f:
            local_manifest = json.load(f)

    releases = []
    latest = None
    try:
        raw_list = fetch_releases(api, repo, token)
        for raw in raw_list:
            if not release_matches_channel(raw, channel):
                continue
            snap = snapshot_release(raw)
            releases.append(snap)
            if tag and snap["tag"] == tag:
                latest = snap
    except Exception as exc:  # noqa: BLE001 - feed 快照失败要在日志里可见
        print(f"warn: fetch releases from API failed: {exc}", file=sys.stderr)

    if latest is None:
        # API 不可用 / 该 tag 还没出现在列表里：用本地材料补一个 latest；
        # 资产地址按 releases/download/<tag>/<name> 拼出来，保证下游 Apply 有包可下。
        fallback_assets = []
        if local_manifest is not None:
            for a in local_manifest.get("assets") or []:
                fallback_assets.append({
                    "name": a.get("name", ""),
                    "url": f"https://github.com/{repo}/releases/download/{tag}/{a.get('name', '')}",
                    "size": a.get("size", 0),
                    "arch": a.get("arch", ""),
                    "sha256": a.get("sha256", ""),
                })
        latest = {
            "tag": tag,
            "version": version,
            "name": version,
            "htmlUrl": f"https://github.com/{repo}/releases/tag/{tag}",
            "publishedAt": built_at,
            "notesMarkdown": "",
            "notesHtml": "",
            "prerelease": channel == "dev",
            "draft": False,
            "manifest": local_manifest,
            "assets": fallback_assets,
        }
        if notes_md and os.path.isfile(notes_md):
            with open(notes_md, "r", encoding="utf-8") as f:
                latest["notesMarkdown"] = f.read()
        releases.insert(0, latest)

    # 把本地 manifest 嵌入 latest（API 列表快照里没有 manifest 内容）。
    if local_manifest is not None:
        latest["manifest"] = local_manifest

    doc = {
        "channel": channel,
        "generatedAt": built_at,
        "repo": repo,
        "latest": latest,
        "releases": releases,
    }

    with open(output, "w", encoding="utf-8") as f:
        json.dump(doc, f, ensure_ascii=False, indent=2)
        f.write("\n")
    print(f"feed written: {output} channel={channel} releases={len(releases)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
