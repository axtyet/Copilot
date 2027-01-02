"""Compare observable feature markers across a change without pinning source paths."""
import argparse
from collections import Counter
from pathlib import Path
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
SCOPE = ("mtsk", "mtskWidgets", "WidgetShared", "mtskTests", "mtskUITests")

# Stable entry identifiers are shared with UI tests. Interpolated IDs use the literal prefix.
ENTRIES = {
    "source.manager.back.button", "bookshelf.groups.inlineAdd.input",
    "bookshelf.groups.rename.", "bookshelf.groups.delete.", "discover.header.more",
    "discover.source.settings", "discover.sourcePicker.settings", "lanReading.enabled",
}
KEY_TESTS = {
    "actuallyPlayingNeverPublishesPausedRate", "bufferingWithPlaybackIntentKeepsRate",
    "pausedPublishesZeroRate", "lanReadingRequiresProEntitlementAndStopsOnDowngrade",
    "testSublineAndChapterHeaderRestoreAccuracy", "testWindowRetryDoesNotJumpAndRejectsChangedWindowCenter",
    "testReconnectIsolatesInFlightAndPreventsStaleCacheOverwrite",
    "testDiscoverFirstMenuItemOpensSourceSettingsWithOneTap", "testSiteManagerBackButtonWorksWithoutSwiping",
    "testReopenedStoreRejectsLateProgressFromPreviousBook",
    "testGateRejectsProgressSaveBeforeConfirmationAndForNonActualSources",
    "storeDoesNotPublishUntilBoundAndBindingAppliesCurrentSnapshot",
    "httpTTSProviderReleasesJSRuntimeAndContextAfterSynthesis",
    "configTransferApplyRevertAndResetKeepLiveTTSStoresInSyncWithoutRepersistingDefaults",
}

# Implementation changes require review only. Avoid local variable names and full expressions.
SIGNALS = {
    "锁屏播放速率": "NowPlayingRatePolicy.rate(",
    "播放状态同步": "updateNowPlaying(",
    "朗读配置单向绑定": ".bindSessionSync(",
    "听书统一倍速入口": ".setPlaybackRate(",
    "首页右滑回退": ".rightSwipeAction(",
    "书源名称截断": ".sourceLabel(",
    "全库续读": "ShelfResumeBook.latest(",
    "切源列表置顶": ".setPinned(",
    "EPUB 嵌套卷名": "volumeTitle:",
    "EPUB 平铺分卷": ".isFlatEPUBVolumePageTitle(",
    "卷头折叠操作": ".onToggleVolume(",
    "重连后隔离旧正文": ".currentGeneration",
    "滚动帧预热": ".prewarm(",
    "半行位置恢复": "lineOffsetFraction:",
    "自动阅读目标章节": ".targetID",
    "自动阅读过期任务隔离": ".waitingToken",
    "邻章补载重试": ".loadAdjacentWindowChapter(",
    "iCloud 上传确认": ".uploadPayloadNames(",
    "实际阅读确认": ".confirmActualReading(",
}


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT).decode("utf-8")


def commit(ref):
    return git("rev-parse", "--verify", "--end-of-options", ref + "^{commit}").strip()


def raw_changes(*args):
    # With renames disabled each raw header is followed by exactly one NUL-delimited path.
    data = git(*args, "--raw", "--no-abbrev", "--no-renames", "-z", "--", *SCOPE)
    fields = iter(data.rstrip("\0").split("\0") if data else [])
    for header, path in zip(fields, fields, strict=True):
        _, _, before, after, status = header.split()
        yield path, before, after, status


SWIFT_TOKEN = re.compile(r'""".*?"""|"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*.*?\*/', re.S)
ENTRY = re.compile(r'\baccessibilityIdentifier\s*(?:\(|=|:)\s*"([^"\\\n]+)')
CONSTANT = re.compile(r'\blet\s+\w+\s*(?::\s*String\s*)?=\s*"([^"\\\n]+)')
IMAGE = re.compile(r'\b(?:Image\s*\(|UIImage\s*\(\s*named:)\s*"([^"\\\n]+)"')
TEST = re.compile(r'\bfunc\s+(test\w+)\s*\(|@Test\b[^{}]*?\bfunc\s+(\w+)\s*\(')
BRACE = re.compile(r'[{}]')
LAN_GATE = re.compile(r'\.\s*(allows|requireResolved)\s*\(\s*\.lanReading\s*\)')


def markers(path, source, tests):
    """Count occurrences across files, keeping test references out of production checks."""
    code = SWIFT_TOKEN.sub(lambda m: " " if m[0].startswith("/") else m[0], source)
    plain = SWIFT_TOKEN.sub(lambda m: " " * len(m[0]), code)
    if path.startswith(("mtskTests/", "mtskUITests/")):
        result = Counter()
        for match in TEST.finditer(plain):
            name = match[1] or match[2]
            result["测试", name] += 1
            # Use the body only to recognize a renamed test. Skip braces inside strings.
            start = plain.find("{", match.end())
            if start < 0:
                continue
            depth = 0
            for brace in BRACE.finditer(plain, start):
                depth += 1 if brace[0] == "{" else -1
                if depth == 0:
                    tests[name] = "".join(code[start + 1:brace.start()].split())
                    break
        return result

    # Stable identifiers can also live in a shared constants file after extraction.
    result = Counter(("入口", name) for name in ENTRY.findall(code))
    result.update(("入口", name) for name in CONSTANT.findall(code) if name in ENTRIES)
    result.update(("图片引用", name) for name in IMAGE.findall(code))
    compact = "".join(plain.split())
    for label, token in SIGNALS.items():
        if count := compact.count(token):
            result["实现", label] = count
    # Count every check, including the checks at service startup and request handling.
    for method in LAN_GATE.findall(plain):
        layer = "界面" if path.startswith(("mtsk/App/", "mtsk/Presentation/")) else "服务"
        result["权限", "局域网阅读" + layer + " " + method] += 1
    return result


def check(base, target):
    changes = list(raw_changes("diff", base, *([target] if target else [])))
    if not target:
        untracked = git("ls-files", "--others", "--exclude-standard", "-z", "--", *SCOPE)
        changes.extend((p, None, None, "A") for p in untracked.split("\0") if p.endswith(".swift"))

    history = set()
    if changes:
        for path, old, _, status in raw_changes("log", base, "--first-parent", "-n", "80", "--format="):
            if status == "M":
                history.add((path, old))

    errors, warnings = [], []
    before, after = Counter(), Counter()
    origins, old_tests, new_tests = {}, {}, {}
    for path, old, new, status in changes:
        if status == "D" and path.endswith((".swift", ".imageset/Contents.json")):
            warnings.append(f"{path} 文件删除或迁移，请确认替代实现")
        if not path.endswith(".swift"):
            continue
        if status != "A":
            found = markers(path, git("cat-file", "blob", old), old_tests)
            before.update(found)
            for key in found:
                origins.setdefault(key, path)
        if status != "D":
            if target:
                source = git("cat-file", "blob", new)
            else:
                source = (ROOT / path).read_text(encoding="utf-8")
                if status == "M":
                    new = git("hash-object", "--", path).strip()
            after.update(markers(path, source, new_tests))
            if (path, new) in history:
                warnings.append(f"{path} 整个文件回到较早版本 {new[:10]}，请核实是否有意恢复")

    # Only the changed files contribute to the net delta. Moving a call cancels its removal.
    added_bodies = Counter(new_tests[name] for name in new_tests.keys() - old_tests.keys())
    for key, lost in (before - after).items():
        kind, label = key
        if kind == "测试" and (body := old_tests.get(label)) and added_bodies[body]:
            added_bodies[body] -= 1
            if label in KEY_TESTS:
                warnings.append(f"{origins[key]} 关键测试「{label}」已改名，请同步 KEY_TESTS")
            continue
        required = (kind == "入口" and label in ENTRIES and not after[key]) or kind == "权限"
        if kind == "测试" and label in KEY_TESTS:
            required = True
        message = f"{origins[key]} {kind}「{label}」减少 {lost} 处"
        (errors if required else warnings).append(message)
    for line in errors:
        print("错误", line)
    for line in warnings:
        print("提醒", line)
    print(f"防回退检查：{len(changes)} 个变动路径，{len(errors)} 个错误，{len(warnings)} 个提醒")
    return int(bool(errors))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", default="HEAD", help="合并前的目标分支提交")
    targets = parser.add_mutually_exclusive_group()
    targets.add_argument("--target", help="已有合并结果的提交，默认检查工作区")
    targets.add_argument("--incoming", help="预演合入指定分支，要求 Git 2.38 以上")
    args = parser.parse_args()
    base = commit(args.base)
    target = commit(args.target) if args.target else None
    print(f"比较基线 {base}", flush=True)
    if args.incoming:
        incoming = commit(args.incoming)
        if base == commit("HEAD") and git("status", "--porcelain", "--", *SCOPE):
            sys.exit("应用或测试有未提交变更，预演无法覆盖这些内容。请先保留修改并使用干净的合并工作区。")
        print(f"预演合入 {incoming}，仅比较提交，不含本地未提交修改", flush=True)
        target = git("merge-tree", "--write-tree", base, incoming).strip()
    elif not target and git("ls-files", "--unmerged"):
        sys.exit("仍有未解决的 Git 冲突，无法检查合并结果")
    print(f"比较目标 {target or '工作区'}")
    return check(base, target)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except subprocess.CalledProcessError as exc:
        if exc.output:
            print(exc.output.decode("utf-8", errors="replace")[:2000], file=sys.stderr)
        sys.exit("无法完成防回退检查，请核对 Git 版本、提交和合并冲突。")
