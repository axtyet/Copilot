"""Backup starred GitHub apps into platform folders and sync daily.

Run by .github/workflows/clone.yml from the repository root.
Layout: <platform>/<owner>-<repo>/  (iOS, macOS, Windows,
HarmonyOS, 跨平台, 其他). README is generated with each app's purpose
and platform so the collection stays understandable over time.
- New stars join automatically; unstarred mirrors are kept, no longer synced.
- EXCLUDE: resource/list/script repos starred as bookmarks only.
- EXTRA: non-starred apps already in this repo, kept in sync.
- NOTES: hand-written (platform, purpose) per repo; unknown new stars
  fall back to keyword detection on description/topics.
- Android-platform apps are skipped entirely (owner does not use
  Android); any existing Android/ directory is pruned on each run.
- Oversized repos (>2.5GB API size, or a file >95MB) are skipped and
  marked in README instead of breaking the push.
"""
import json, os, re, shutil, subprocess, sys, tempfile, urllib.request
from datetime import datetime, timedelta, timezone

USER = "axtyet"
MAX_REPO_KB = 2_500_000
MAX_FILE_BYTES = 95 * 1024 * 1024
PLATFORMS = ["iOS", "macOS", "Windows", "HarmonyOS", "跨平台", "其他"]
# Platforms never backed up: repos classified as one of these are skipped
# (not synced, not listed in README), and a leftover top-level directory
# for the platform is deleted on every run.
SKIP_PLATFORMS = {"Android"}

EXCLUDE = {
    "jaywcjlove/awesome-mac", "1c7/chinese-independent-developer",
    "bebound/AltGallery", "Zitann/HarmonyOS-Haps", "youhunwl/TVAPP",
    "zilong7728/Collect-IPTV", "guoyue2010/lxmusic-",
    "lubin776/tvbox-api-backup", "Moli-X/Resources",
    "Script-Hub-Org/Script-Hub", "power721/alist-tvbox",
    "zhosix/sidekite",
}

EXTRA = [  # non-starred apps kept from before
    ("Predidit/Kazumi", "main"),
    ("MoeKoeMusic/MoeKoeMusic", "main"),
    ("algerkong/AlgerMusicPlayer", "main"),
]

# full_name -> (platform, purpose in Chinese)
NOTES = {
    "cloudmantou/mtsk-open-source": ("iOS", "红笺墨语阅读器：EPUB/TXT/在线书源/漫画/听书"),
    "skinghaw/LX-FMusic": ("iOS", "第三方音乐播放器，可导入 LX 音源脚本（仅发布安装包）"),
    "pcccccc/AngelLive": ("跨平台", "聚合直播播放器（iOS/macOS/Apple TV）"),
    "TomoeMami/HomenaPod": ("HarmonyOS", "播客应用 AntennaPod 的鸿蒙移植版"),
    "tljk/FlClash-ohos": ("HarmonyOS", "基于 ClashMeta 的代理客户端（鸿蒙版）"),
    "dev4harmony/PiliPlus": ("HarmonyOS", "哔哩哔哩第三方客户端 PiliPlus（鸿蒙版）"),
    "ErBWs/Kazumi": ("HarmonyOS", "番剧采集应用 Kazumi 的鸿蒙版发布仓库"),
    "Koimsurai/Arke": ("Windows", "Rust 编写的快速文件管理器"),
    "cwe88108/free-new-desk-public": ("Windows", "兼容 TVBox/影视仓接口的桌面影音播放器"),
    "wzh4869/AppPorts": ("macOS", "把应用迁移到外置存储、释放本地空间"),
    "kmgcc/Muci": ("macOS", "本地音乐播放器，动态歌词与音频可视化"),
    "jipika/WaifuX": ("macOS", "Wallhaven/MotionBG 动漫壁纸应用"),
    "NavoMessenger/Navo": ("跨平台", "非官方 Telegram 客户端（Android/Windows/macOS）"),
    "Ainanya21/AinanPlayer": ("其他", "支持 CatVod/CMS 协议的影视流媒体播放器"),
    "Sle2p/AniCh": ("跨平台", "支持超分辨率的在线动漫弹幕应用"),
    "shawnxie94/infinitum": ("跨平台", "基于 RSS 的资讯聚合工作台"),
    "Predidit/Kazumi": ("跨平台", "基于自定义规则的番剧采集应用，支持弹幕与超分辨率"),
    "MoeKoeMusic/MoeKoeMusic": ("跨平台", "酷狗第三方音乐客户端"),
    "algerkong/AlgerMusicPlayer": ("跨平台", "第三方音乐播放器，含桌面歌词与远程控制"),
    "Moriafly/SaltPlayerSource": ("Android", "椒盐音乐：本地音乐播放器"),  # Android: skipped
    "MetaCubeX/ClashMetaForAndroid": ("Android", "ClashMeta 代理客户端"),  # Android: skipped
    "iosrxwy/MacAssistant": ("macOS", "原生 SwiftUI 工具箱：macOS 系统维护与 Apple 二进制处理"),
    "1c7/chinese-independent-developer": ("其他", "中国独立开发者项目列表"),
    "bebound/AltGallery": ("iOS", "精选 AltStore 软件源：开源 iOS 应用汇聚"),
    "guoyue2010/lxmusic-": ("其他", "洛雪音乐音源合集"),
    "lubin776/tvbox-api-backup": ("其他", "TVBox 接口与直播源自动备份"),
    "Moli-X/Resources": ("其他", "QuantumultX/Loon/Surge 配置与脚本"),
    "Script-Hub-Org/Script-Hub": ("其他", "代理软件重写与规则集转换工具"),
    "zilong7728/Collect-IPTV": ("其他", "IPTV 节目源收集"),
    "Zitann/HarmonyOS-Haps": ("HarmonyOS", "鸿蒙 Next Hap 安装包合集"),
    "crmne/spotifast": ("macOS", "Rust 编写的轻量 Spotify 客户端，支持本地播放"),
    "kda2495/IPA_Downloader": ("跨平台", "下载已购 App Store 应用 IPA 的脚本（含已下架应用）"),
    "coflyn/Mori": ("其他", "媒体下载工具（App + 命令行）"),
    "concord-net/FlClash": ("其他", "基于 ClashMeta 的多平台代理客户端"),
    "oilycn/Gnoix": ("iOS", "iOS 宿主容器：端内自签、流媒体点播与直播、小说阅读"),
    "kue02/Krss": ("其他", "自托管 RSS 阅读器，支持 AI 摘要与翻译"),
    "soci-art/3uFPSync-iOS": ("其他", "安装 3uTools 下载的加密 IPA"),
    "mihomo-party-org/clash-party": ("其他", "Mihomo 代理的图形客户端（Clash Party）"),
    "Aminark/legado-ios": ("iOS", "小浣熊阅读：兼容 Legado 书源的 iOS/iPadOS 小说阅读器"),
    "Chevey339/kelivo": ("跨平台", "跨平台 LLM 客户端（Flutter），自填 API Key 或登录订阅账号，支持 OpenAI/Gemini/Claude/DeepSeek/OpenRouter 及 OpenAI 兼容服务"),
    "EEliberto/Pastel-macOS": ("macOS", "查找 App 版本记录并下载 IPA（汇集 Timbrd/Agzy/Bilin/Apple 版本源）"),
    "nfzerox/macOSOniPad": ("跨平台", "在 iPad Pro（A12Z）上原生运行 macOS"),
}

# legacy root dirs from the old layout -> frozen destination if the app
# is no longer synced; deleted when a fresh mirror exists
LEGACY = {
    "AlgerMusicPlayer": "跨平台/algerkong-AlgerMusicPlayer",
    "AniCh": "跨平台/Sle2p-AniCh",
    "Kazumi": "跨平台/Predidit-Kazumi",
    "MoeKoeMusic": "跨平台/iAJue-MoeKoeMusic",
}

PLATFORM_KEYWORDS = [
    ("HarmonyOS", r"harmony|鸿蒙|ohos"),
    ("iOS", r"\bios\b|iphone|ipad|swiftui"),
    ("Android", r"android|安卓"),
    ("macOS", r"macos|\bmac\b"),
    ("Windows", r"windows"),
]


def note_for(repo):
    full = repo["full_name"]
    if full in NOTES:
        return NOTES[full]
    text = " ".join([repo.get("description") or "",
                     " ".join(repo.get("topics") or [])]).lower()
    hits = [p for p, kw in PLATFORM_KEYWORDS if re.search(kw, text)]
    platform = hits[0] if len(hits) == 1 else ("跨平台" if hits else "其他")
    return platform, (repo.get("description") or "（待补充用途）")


def dest_for(repo):
    platform, _ = note_for(repo)
    return os.path.join(platform, f"{repo['owner']['login']}-{repo['name']}")


ZH_READMES = ["README_zh.md", "README.zh-CN.md", "README_zh-CN.md",
              "README_CN.md", "README-zh.md", "README.zh.md",
              "docs/README_zh.md", "README.md"]

def _clean_md(line):
    line = re.sub(r"!\[[^\]]*\]\([^)]*\)", "", line)      # images/badges
    line = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", line)  # links
    line = re.sub(r"<[^>]+>", "", line)                      # html
    return line.strip(" \t#>*`-")

def purpose_from_readme(dest):
    """First meaningful Chinese sentence from the mirrored README files."""
    for name in ZH_READMES:
        path = os.path.join(dest, name)
        if not os.path.isfile(path):
            continue
        try:
            text = open(path, encoding="utf-8", errors="ignore").read(60000)
        except OSError:
            continue
        best = None
        for raw in text.splitlines():
            line = _clean_md(raw)
            if len(re.findall(r"[\u4e00-\u9fff]", line)) < 8:
                continue
            if any(k in line for k in ("更新日志", "下载地址", "安装方法",
                                       "注意事项", "免责声明", "许可证",
                                       "交流群", "赞助", "捐赠")):
                continue
            if any(k in line for k in ("是一款", "是一个", "支持", "用于",
                                       "播放器", "客户端", "应用", "工具")):
                return line[:90]
            if best is None and 10 <= len(line) <= 120:
                best = line
        if best:
            return best[:90]
    return None

def purpose_for(repo):
    """Curated Chinese NOTES first (README excerpts can misfire), then
    Chinese README excerpt, then English description."""
    if repo["full_name"] in NOTES:
        return NOTES[repo["full_name"]][1]
    from_readme = purpose_from_readme(dest_for(repo))
    if from_readme:
        return from_readme
    return repo.get("description") or "-"


def api(path):
    req = urllib.request.Request(
        f"https://api.github.com{path}",
        headers={"Accept": "application/vnd.github+json",
                 "User-Agent": "osscache-starred-sync"})
    token = os.environ.get("GITHUB_TOKEN")
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.load(r)


def fetch_starred():
    repos, page = [], 1
    while True:
        batch = api(f"/users/{USER}/starred?per_page=100&page={page}")
        if not batch:
            return repos
        repos += batch
        page += 1


def sync(repo):
    full = repo["full_name"]
    dest = dest_for(repo)
    if repo.get("size", 0) > MAX_REPO_KB:
        return f"跳过（仓库约 {repo['size'] // 1024}MB，超过上限）"
    with tempfile.TemporaryDirectory() as tmp:
        clone = os.path.join(tmp, "clone")
        cmd = ["git", "clone", "--depth", "1", "-q",
               "-b", repo["default_branch"],
               f"https://github.com/{full}.git", clone]
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode != 0:
            return f"同步失败（{r.stderr.strip()[:120]}）"
        for dirpath, dirs, files in os.walk(clone):
            if ".git" in dirs:
                dirs.remove(".git")
            for fn in files:
                p = os.path.join(dirpath, fn)
                if os.path.isfile(p) and not os.path.islink(p) \
                        and os.path.getsize(p) > MAX_FILE_BYTES:
                    return f"跳过（含超大文件 {fn}）"
        if os.path.isdir(dest):
            shutil.rmtree(dest)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        shutil.copytree(clone, dest, symlinks=True,
                        ignore_dangling_symlinks=True,
                        ignore=shutil.ignore_patterns(".git"))
    return "已备份"


def esc(text):
    return (text or "").replace("|", "\\|").replace("\n", " ").strip()


STATE_PATH = os.path.join(".github", "scripts", "sync_state.json")
BEIJING = timezone(timedelta(hours=8))

def now_beijing():
    return datetime.now(BEIJING).strftime("%Y-%m-%d %H:%M")

def load_state():
    try:
        return json.load(open(STATE_PATH, encoding="utf-8"))
    except Exception:
        return {}

def save_state(state):
    os.makedirs(os.path.dirname(STATE_PATH), exist_ok=True)
    with open(STATE_PATH, "w", encoding="utf-8") as f:
        json.dump(state, f, ensure_ascii=False, indent=2, sort_keys=True)
        f.write("\n")


def write_readme(backed, excluded, state):
    lines = ["# OssCache", "",
             "开源应用备份：自动收录本账号 star 的应用仓库，按平台分目录，每天同步一次。",
             "资源/列表类 star 只收录链接、不备份；🟢 已备份，🟡 不再拉取。",
             "同步时间为北京时间（YYYY-MM-DD HH:mm），为该应用最近一次同步成功的时间；",
             "资源/列表类为最近一次检查更新的时间。", ""]
    for platform in PLATFORMS:
        rows = [(r, s) for r, s in backed if note_for(r)[0] == platform]
        if not rows:
            continue
        lines += [f"## {platform}", "",
                  "| 应用 | 用途 | 语言 | Stars | 状态 | 同步时间 |",
                  "|---|---|---|---|---|---|"]
        for repo, status in sorted(rows, key=lambda x: x[0]["full_name"].lower()):
            full = repo["full_name"]
            lines.append(
                f"| [{full}](https://github.com/{full}) "
                f"| {esc(purpose_for(repo))[:90]} "
                f"| {repo.get('language') or '-'} | {repo['stargazers_count']} "
                f"| {'🟢' if status == '已备份' else '🟡'} "
                f"| {state.get(full, '-')} |")
        lines.append("")
    lines += ["## 资源/列表类（只收录链接，不备份）", "",
              "| 仓库 | 用途 | Stars | 同步时间 |", "|---|---|---|---|"]
    for repo in excluded:
        full = repo["full_name"]
        lines.append(f"| [{full}](https://github.com/{full}) "
                     f"| {esc(purpose_for(repo))[:90]} "
                     f"| {repo['stargazers_count']} "
                     f"| {state.get(full, '-')} |")
    lines += ["", "## 说明", "",
              "- 同步由 `.github/workflows/clone.yml` 每天执行，逻辑在 "
              "`.github/scripts/sync_starred.py`；新 star 的应用自动加入备份。",
              "- 用途与平台标注在脚本的 `NOTES` 表中维护；排除列表为 `EXCLUDE`。",
              "- 每行同步时间记录在 `.github/scripts/sync_state.json`，同步成功时更新；"
              "同步失败或不再拉取（🟡）保留上次时间。",
              "- 本仓库为上游内容的镜像备份，版权归各上游作者所有。", ""]
    open("README.md", "w", encoding="utf-8").write("\n".join(lines))


def main():
    state = load_state()
    run_time = now_beijing()
    starred = fetch_starred()
    backed, excluded, seen = [], [], set()
    for repo in sorted(starred, key=lambda r: r["full_name"].lower()):
        full = repo["full_name"]
        if repo["owner"]["login"] == USER:
            continue
        seen.add(full)
        if note_for(repo)[0] in SKIP_PLATFORMS:
            print(full, "-> skipped (Android platform)")
            continue
        if full in EXCLUDE:
            state[full] = run_time
            excluded.append(repo)
        else:
            try:
                status = sync(repo)
            except Exception as e:  # one bad repo must not kill the run
                status = f"同步失败（{type(e).__name__}）"
                print("WARN", full, e)
            print(full, "->", dest_for(repo), status)
            if status == "已备份":
                state[full] = run_time
            backed.append((repo, status))
    for full, branch in EXTRA:
        if full in seen:
            continue
        try:
            repo = api(f"/repos/{full}")
        except Exception as e:
            owner, name = full.split("/")
            repo = {"full_name": full, "name": name,
                    "owner": {"login": owner}, "default_branch": branch,
                    "language": None, "stargazers_count": 0,
                    "description": "", "size": 0}
            backed.append((repo, f"同步失败（{e}）"))
            seen.add(full)
            continue
        if note_for(repo)[0] in SKIP_PLATFORMS:
            print(full, "-> skipped (Android platform, extra)")
            continue
        try:
            status = sync(repo)
        except Exception as e:
            status = f"同步失败（{type(e).__name__}）"
            print("WARN", full, e)
        print(full, "->", dest_for(repo), status, "(extra)")
        if status == "已备份":
            state[full] = run_time
        backed.append((repo, status))
        seen.add(full)
    for old in LEGACY:
        if os.path.isdir(old):
            shutil.rmtree(old)
            print("removed legacy", old)
    dup = os.path.join("跨平台", "iAJue-MoeKoeMusic")  # repo moved org
    if os.path.isdir(dup):
        shutil.rmtree(dup)
        print("removed duplicate", dup)
    for platform in SKIP_PLATFORMS:
        if os.path.isdir(platform):
            shutil.rmtree(platform)
            print("removed skipped platform dir", platform)
    keep = {dest_for(r) for r, _ in backed}
    frozen = []
    for platform in PLATFORMS:
        if not os.path.isdir(platform):
            continue
        for name in sorted(os.listdir(platform)):
            path = os.path.join(platform, name)
            if os.path.isdir(path) and path not in keep:
                if name in {os.path.basename(k) for k in keep}:
                    shutil.rmtree(path)  # platform changed; stale duplicate
                    print("removed stale duplicate", path)
                else:
                    frozen.append(path)
    for path in frozen:  # keep in the platform list, marked 🟡
        dirname = os.path.basename(path)
        owner, _, name = dirname.partition("-")
        full = f"{owner}/{name}"
        try:
            repo = api(f"/repos/{full}")
        except Exception:
            repo = {"full_name": full, "name": name,
                    "owner": {"login": owner}, "default_branch": "main",
                    "language": None, "stargazers_count": 0,
                    "description": "", "size": 0}
        if full not in NOTES:  # platform comes from the folder it sits in
            NOTES[full] = (os.path.dirname(path), repo.get("description") or "（待补充用途）")
        backed.append((repo, "不再拉取"))
    save_state(state)
    write_readme(backed, excluded, state)
    ok = sum(1 for _, s in backed if s == "已备份")
    print(f"done: {ok}/{len(backed)} backed up, {len(excluded)} excluded, "
          f"{len(frozen)} frozen")
    return 0


if __name__ == "__main__":
    sys.exit(main())
