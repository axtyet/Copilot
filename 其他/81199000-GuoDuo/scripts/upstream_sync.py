#!/usr/bin/env python3
"""上游 jackotom/hongguo-drama 自动同步 + 实测。

  python3 scripts/upstream_sync.py            检查上游；有更新就同步到工作区、打本地补丁、构建核心、实测取源
  python3 scripts/upstream_sync.py --check    只看上游有没有新提交、改了哪些我们用的文件，不动工作区

退出码：0 = 已是最新或同步并实测通过；10 = 上游有更新但只动了我们不用的文件（只更新 UPSTREAM_COMMIT）；
        2 = 本地补丁打不上（上游改到了同一处，要人看）；3 = 实测没过（不提交，工作区还原）；1 = 其它错误。
同步通过后只在本地提交，不发版；发版仍由维护者跑 release.sh（或 upstream_watch.sh 带 --release）。

我们对上游文件的本地改动全部写在 PATCHES 里：每条是「上游原文 → 我们的写法」。同步时按条替换；
上游原文找不到 = 上游改了那一处，脚本停下来要人看，绝不会悄悄丢掉本地改动。
"""
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
UP_REPO = "https://github.com/jackotom/hongguo-drama.git"
CACHE = pathlib.Path(os.environ.get("HG_UPSTREAM_DIR", pathlib.Path.home() / ".cache/guoduo/hongguo-drama"))

# 我们用到的上游文件：本地名 → 上游路径
FILES = {
    "account-session.js": "src/native/account-session.js",
    "app-source.js": "src/native/app-source.js",
    "catalog.js": "src/native/catalog.js",
    "danmaku-sign.js": "src/native/danmaku-sign.js",
    "danmaku.js": "src/native/danmaku.js",
    "download-quality.js": "src/native/download-quality.js",
    "hema.js": "src/native/hema.js",
    "hongguo-app-catalog.js": "src/native/hongguo-app-catalog.js",
    "hongguo-app-search.js": "src/native/hongguo-app-search.js",
    "playback-device.js": "src/native/playback-device.js",
    "playback-signature.js": "src/native/playback-signature.js",
    "playback-v5.js": "src/native/playback-v5.js",
    "public-details.js": "src/native/public-details.js",
    "public.js": "android/web/public.js",
    "request-signal.js": "src/native/request-signal.js",
    "sm3.js": "src/native/sm3.js",
    "xifan.js": "src/native/xifan.js",
}

# 本地改动：(文件, 上游原文, 我们的写法, 说明)
PATCHES = [
    ("app-source.js",
     "    if (!['/reading/distribution/category/landpage/v/', '/reading/bookapi/bookmall/cell/change/v'].includes(apiPath)) {",
     "    if (!['/reading/distribution/category/landpage/v/', '/reading/bookapi/bookmall/cell/change/v', '/novel/player/video_detail/v1/', '/reading/bookapi/bookmall/tab/v1/', '/reading/bookapi/search/suggest/v1/', '/api/novel/origin/album/get_video_list/v1/', '/reading/ugc/novel_comment/book/v1/', '/reading/ugc/novel_comment/item/v1/'].includes(apiPath)) {",
     "放行剧集详情（每集评论/点赞）+ 首页频道 + 搜索联想 + 系列剧选季 + 整部剧评 + 分集评论"),
    ("app-source.js",
     "                        ...(requestedQuality === 'auto' ? {} : { width: selected.width, height: selected.height }) });",
     "                        width: selected.width, height: selected.height, bitrate: Number(selected.item.bitrate || selected.item.video_meta?.bitrate) || 0 });  // GuoDuo：推荐缓存按横竖分桶、清晰度按码率选，auto 也带上宽高和码率",
     "片源带回宽高和码率（清晰度切换用）"),
    ("app-source.js",
     "    if (!['/reading/user/info/v1/', '/reading/bookapi/read_history/list/v1/', '/reading/bookapi/read_progress/list/v1/', '/reading/bookapi/multi-detail/v1/'].includes(apiPath)) {",
     "    if (!['/reading/user/info/v1/', '/reading/bookapi/read_history/list/v1/', '/reading/bookapi/read_progress/list/v1/', '/reading/bookapi/multi-detail/v1/', '/reading/bookapi/bookshelf/video/info/v1/', '/reading/user/subscribe/list/v1/'].includes(apiPath)) {",
     "放行账号收藏接口（云端追剧书架）+ 预约列表"),
    ("app-source.js",
     "module.exports = { fetchAppPlayUrl, signedSearchRequest, signedMetadataRequest, signedAccountRequest, parseSearchInteger, preserveLargeJsonIntegers, requestJson, SEARCH_API, SEARCH_UA };",
     "module.exports = { fetchAppPlayUrl, signedSearchRequest, signedMetadataRequest, signedAccountRequest, parseSearchInteger, preserveLargeJsonIntegers, requestJson, SEARCH_API, SEARCH_UA, signRaw: { buildMedusa, helios, xGorgon, branchOf, md5, pythonUrlEncode } };",
     "导出签名原语给手机号登录（passport）用"),
    ("account-session.js", "  async function verify(targetCredentials) {\n    return parsePassportProfile(await webJson('/passport/account/info/v2/', {}, new CookieJar(targetCredentials.cookie)));\n  }",
     "  async function verify(targetCredentials) {\n    // GuoDuo：手机号登录拿到的是 App 会话（绑登录那台设备），用 App 账号接口验；扫码登录仍走官网\n    if (targetCredentials.deviceId && targetCredentials.installId && targetCredentials.cdid) {\n      const identity = { device_id: targetCredentials.deviceId, iid: targetCredentials.installId, cdid: targetCredentials.cdid };\n      const signed = signedAccountRequest('/reading/user/info/v1/', {}, identity);\n      const payload = await accountRequest(signed.url, { method: 'GET', headers: { ...signed.headers, Cookie: targetCredentials.cookie } },\n        Date.now() + 12000, AbortSignal.timeout(12000));\n      const code = Number(payload?.code ?? 0);\n      if (code === 100004 || /session_expired/i.test(String(payload?.message || ''))) throw new Error('会话过期，请重新登录');\n      if (code !== 0) throw new Error(`账号资料读取失败（${code}）`);\n      const id = String(payload?.data?.biz_user_id || payload?.data?.user_id || '').trim();\n      if (!/^\\d{1,30}$/.test(id) || !/[1-9]/.test(id)) throw new Error('登录态未通过红果账号验证，请重新登录');\n      return { id, nickname: cleanText(payload.data.user_name) || '红果用户' };\n    }\n    return parsePassportProfile(await webJson('/passport/account/info/v2/', {}, new CookieJar(targetCredentials.cookie)));\n  }",
     "手机号登录（App 会话）用 App 账号接口验证"),
    ("account-session.js", "    async completeWebLogin(cookie) {\n      const attempt = ++loginGeneration;\n      login = null;\n      const token = generation;\n      const nextProfile = await withTimeout(verify({ cookie }), 15000, '账号资料验证超时，请重试');\n      if (attempt !== loginGeneration || token !== generation) return { success: true, status: 'cancelled' };\n      const nextCredentials = { cookie };",
     "    async completeWebLogin(cookie, extra = {}) {\n      const attempt = ++loginGeneration;\n      login = null;\n      const token = generation;\n      const nextProfile = await withTimeout(verify({ cookie, ...extra }), 15000, '账号资料验证超时，请重试');\n      if (attempt !== loginGeneration || token !== generation) return { success: true, status: 'cancelled' };\n      const nextCredentials = { cookie, ...extra };",
     "completeWebLogin 带上登录设备（手机号登录）"),
    ("catalog.js", "require('./web-media-guard')", "require('../shims/web-media-guard.js')", "web-media-guard 用 JSC 替身"),
    ("hema.js", "require('./web-media-guard')", "require('../shims/web-media-guard.js')", "web-media-guard 用 JSC 替身"),
    ("xifan.js", "require('./web-media-guard')", "require('../shims/web-media-guard.js')", "web-media-guard 用 JSC 替身"),
    ("public.js", "import request from './transport.js';", "import request from '../shims/transport.js';", "transport 用 JSC 替身"),
    ("app-source.js", "require('./sdk-playback')", "require('../shims/sdk-playback.js')", "sdk-playback（macOS 子进程）用空替身"),
    ("app-source.js",
     "            channel: 'vivo_8662_64', device_platform: 'android', device_type: 'PGT-AN10',\n            os_version: '12', update_version_code: '74332',\n",
     "            channel: 'vivo_8662_64', device_platform: 'android', device_type: 'PGT-AN10',\n            os_version: '12', update_version_code: '74332',\n"
     "            // GuoDuo：video_tab 补全设备参数（同绿果TV 2.0.8），缺了服务端回空包\n"
     "            os: 'android', ssmix: 'a', manifest_version_code: '74332', resolution: '1920*1080', dpi: '280',\n"
     "            device_brand: 'HONOR', language: 'zh', os_api: '31', ac: 'wifi', host_abi: 'arm64-v8a',\n"
     "            dragon_device_type: 'phone', pv_player: '74332', compliance_status: '0', need_personal_recommend: '1',\n"
     "            player_so_load: '1', is_android_pad_screen: '0', rom_version: 'V417IR+release-keys',\n",
     "video_tab 补全设备参数"),
    ("playback-v5.js", (ROOT / "core/patches/v5-medusa.orig.js").read_text(encoding="utf-8"),
     (ROOT / "core/patches/v5-medusa.ours.js").read_text(encoding="utf-8"), "Medusa 设备段补全（同绿果TV 2.0.8）"),
    ("playback-device.js",
     "const REGISTER_URL = 'https://log5-applog-lf.fqnovel.com/service/2/device_register/?tt_data=a&cronet_version=8d40f833_2026-03-03&ttnet_version=4.2.243.31-douyin&use_store_region_cookie=1';",
     "// 注册域名按机房分号（-lf/-lq 等）。个别网络只对其中一两个做干扰，逐个域名尝试能提高注册成功率。\nconst REGISTER_HOSTS = [\n    'https://log5-applog-lf.fqnovel.com',\n    'https://log5-applog.fqnovel.com',\n    'https://log0-applog-lf.fqnovel.com',\n];\nconst REGISTER_PATH = '/service/2/device_register/?tt_data=a&cronet_version=8d40f833_2026-03-03&ttnet_version=4.2.243.31-douyin&use_store_region_cookie=1';", "设备注册多域名轮询（避免单机房被干扰注册失败）"),
    ("playback-device.js",
     "            const response = await requestJson(REGISTER_URL, {\n                method: 'POST',\n                headers: {\n                    'User-Agent': 'com.phoenix.read/72232 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3)',\n                    Accept: 'application/json', 'Content-Type': 'application/octet-stream;tt-data=a',\n                    'log-encode-type': 'gzip', 'x-ss-dp': '8662', 'x-ss-req-ticket': String(now),\n                    'x-vc-bdturing-sdk-version': '4.0.3.cn', lc: '101', 'sdk-version': '2',\n                    'passport-sdk-version': '5051452', 'x-neptune': '-8|50:51:59:30:40:47:49:39',\n                    'x-ss-stub': crypto.createHash('md5').update(data).digest('hex').toUpperCase(),\n                },\n                data,\n            }, Date.now() + 8000, request.signal);\n            throwIfAborted(request.signal);\n            const device_id = responseId(response, 'device_id');",
     "            const stub = crypto.createHash('md5').update(data).digest('hex').toUpperCase();\n            let response;\n            let lastError;\n            for (const base of REGISTER_HOSTS) {\n                throwIfAborted(request.signal);\n                try {\n                    response = await requestJson(base + REGISTER_PATH, {\n                        method: 'POST',\n                        headers: {\n                            'User-Agent': 'com.phoenix.read/72232 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3)',\n                            Accept: 'application/json', 'Content-Type': 'application/octet-stream;tt-data=a',\n                            'log-encode-type': 'gzip', 'x-ss-dp': '8662', 'x-ss-req-ticket': String(now),\n                            'x-vc-bdturing-sdk-version': '4.0.3.cn', lc: '101', 'sdk-version': '2',\n                            'passport-sdk-version': '5051452', 'x-neptune': '-8|50:51:59:30:40:47:49:39',\n                            'x-ss-stub': stub,\n                        },\n                        data,\n                    }, Date.now() + 8000, request.signal);\n                    break;\n                } catch (error) {\n                    lastError = error;\n                    if (request.signal.aborted) break;\n                }\n            }\n            throwIfAborted(request.signal);\n            if (!response) throw lastError || Object.assign(new Error('Invalid registration'), { code: 'INVALID_RESPONSE' });\n            const device_id = responseId(response, 'device_id');", "设备注册多域名轮询——请求循环"),
]

# 实测：搜这几部剧，每部取前 N 集播放地址（真实网络）
SMOKE_KEYWORDS = ["小安寻亲", "闪婚", "神医"]
SMOKE_EPISODES = 3


def sh(*args, cwd=None, check=True, capture=True):
    r = subprocess.run(args, cwd=cwd, text=True, capture_output=capture)
    if check and r.returncode != 0:
        raise SystemExit(f"命令失败：{' '.join(args)}\n{r.stdout}\n{r.stderr}")
    return r.stdout.strip() if capture else ""


def upstream_head():
    if not (CACHE / ".git").exists():
        CACHE.parent.mkdir(parents=True, exist_ok=True)
        sh("git", "clone", "-q", UP_REPO, str(CACHE))
    sh("git", "fetch", "-q", "origin", cwd=CACHE)
    return sh("git", "rev-parse", "origin/HEAD", cwd=CACHE)


def pinned():
    return (ROOT / "core/UPSTREAM_COMMIT").read_text().split()[-1]


def changed_files(old, new):
    out = sh("git", "diff", "--name-only", old, new, "--", *FILES.values(), cwd=CACHE)
    return [p for p in out.splitlines() if p]


def apply(new):
    """把上游 new 的文件写进 core/upstream/，再打本地补丁；补丁打不上返回失败列表"""
    up = ROOT / "core/upstream"
    for local, path in FILES.items():
        (up / local).write_text(sh("git", "show", f"{new}:{path}", cwd=CACHE) + "\n", encoding="utf-8")
    failed = []
    for local, orig, ours, why in PATCHES:
        p = up / local
        s = p.read_text(encoding="utf-8")
        if s.count(orig) == 1:
            p.write_text(s.replace(orig, ours), encoding="utf-8")
        elif ours in s:
            pass   # 上游自己改成了我们的写法
        else:
            failed.append(f"{local}：{why}")
    return failed


def smoke():
    """拿刚同步的核心实测：搜剧 → 取分集 → 取播放地址。返回 (成功, 总数, 明细)"""
    js = r"""
const path = require('node:path');
const dir = process.argv[2], kws = JSON.parse(process.argv[3]), N = +process.argv[4];
const { fetchAppPlayUrl, signedMetadataRequest, requestJson } = require(path.join(dir, 'app-source.js'));
const { searchApp } = require(path.join(dir, 'hongguo-app-search.js'));
const { fetchPublicFallback } = require(path.join(dir, '..', 'web-fallback.cjs'));
(async () => {
  let ok = 0, total = 0, app = 0, web = 0; const lines = [];
  for (const kw of kws) {
    let sid;
    try { sid = String((await searchApp(kw, { page: 1 })).results[0].series_id); }
    catch (e) { lines.push(`搜索「${kw}」失败 ${e.code || ''} ${e.message}`); total += N; continue; }
    const body = { series_id: sid, biz_param: { caller_scene: 'single_col', detail_page_version: 0, from_video_id: '',
      need_all_video_definition: false, need_mp4_align: false, source: 4, video_id_type: 1 } };
    const s = signedMetadataRequest('/novel/player/video_detail/v1/', {}, body);
    const j = await requestJson(s.url, { method: 'POST', headers: s.headers, data: s.body }, Date.now() + 15000).catch(e => ({ e }));
    // 前 N-1 集 + 第 10 集：官网兜底只放前 5 集（2026-11-23 实测第 6 集起 403），只测前几集会把「后面全挂」测成通过
    const list = j?.data?.video_data?.video_list || [];
    const vids = [...list.slice(0, Math.max(1, N - 1)), list[9] || list[list.length - 1]].filter(Boolean).map(v => String(v.vid));
    if (!vids.length) { lines.push(`「${kw}」取分集失败`); total += N; continue; }
    for (const vid of vids) {
      total++;
      // 与 App 一致：App 接口取不到再走官网兜底（core/web-fallback.cjs），任一条通就算能播
      try { await fetchAppPlayUrl(vid, {}); ok++; app++; continue; }
      catch (e) {
        try { await fetchPublicFallback(vid); ok++; web++; }
        catch (w) { lines.push(`「${kw}」${vid} App ${e.code || ''} ${String(e.message).slice(0, 40)}；官网兜底 ${w.code || ''} ${String(w.message).slice(0, 30)}`); }
      }
    }
  }
  lines.unshift(`App 接口 ${app} 集，官网兜底 360P ${web} 集`);
  console.log(JSON.stringify({ ok, total, lines }));
})().catch(e => console.log(JSON.stringify({ ok: 0, total: 1, lines: [String(e.message)] })));
"""
    with tempfile.TemporaryDirectory() as td:
        td = pathlib.Path(td)
        shutil.copytree(ROOT / "core/upstream", td / "upstream")
        shutil.copytree(ROOT / "core/shims", td / "shims")
        shutil.copy(ROOT / "core/web-fallback.cjs", td / "web-fallback.cjs")
        nm = CACHE / "node_modules"
        if not (nm / "axios").exists():
            sh("npm", "i", "--silent", "--no-audit", "--no-fund", "axios", cwd=CACHE)
        (td / "node_modules").symlink_to(nm)
        (td / "smoke.cjs").write_text(js, encoding="utf-8")
        env = dict(os.environ, HOME=str(td))
        r = subprocess.run(["node", str(td / "smoke.cjs"), str(td / "upstream"), json.dumps(SMOKE_KEYWORDS), str(SMOKE_EPISODES)],
                           text=True, capture_output=True, env=env, timeout=300)
        try:
            d = json.loads(r.stdout.strip().splitlines()[-1])
        except Exception:  # noqa: BLE001
            d = {"ok": 0, "total": 1, "lines": [r.stderr[-300:]]}
    return d["ok"], d["total"], d["lines"]


def main():
    check_only = "--check" in sys.argv
    old, new = pinned(), upstream_head()
    subject = sh("git", "log", "-1", "--format=%s", new, cwd=CACHE)
    if old == new:
        print(f"上游已是最新：{new[:7]} {subject}")
        return 0
    log = sh("git", "log", "--format=%h %ad %s", "--date=format:%m-%d", f"{old}..{new}", cwd=CACHE)
    files = changed_files(old, new)
    print(f"上游有新提交（{old[:7]} → {new[:7]}）：\n{log}")
    print("我们用到的文件里改了：" + ("、".join(pathlib.Path(f).name for f in files) or "没有"))
    if check_only:
        return 0
    if sh("git", "status", "--porcelain", "--untracked-files=no", "--", "core", cwd=ROOT):
        raise SystemExit("core/ 有未提交改动，先处理")

    if not files:
        (ROOT / "core/UPSTREAM_COMMIT").write_text(f"jackotom/hongguo-drama {new}\n")
        sh("git", "add", "core/UPSTREAM_COMMIT", cwd=ROOT)
        sh("git", "commit", "-qm", f"chore(上游): 记录 hongguo-drama {new[:7]}（没改到我们用的文件）", cwd=ROOT)
        print("只更新了 UPSTREAM_COMMIT")
        return 10

    failed = apply(new)
    if failed:
        sh("git", "checkout", "--", "core/upstream", cwd=ROOT)
        print("❌ 本地补丁打不上（上游改到了同一处），已还原，要人看：\n  " + "\n  ".join(failed))
        return 2

    ok, total, lines = smoke()
    print(f"实测取源：{ok}/{total}")
    for ln in lines:
        print(("  · " if ln.startswith("App 接口 ") else "  ✗ ") + ln)
    if total == 0 or ok < total * 0.8:
        sh("git", "checkout", "--", "core/upstream", cwd=ROOT)
        print("❌ 实测没过，已还原，不提交")
        return 3

    sh("node", "build.cjs", cwd=ROOT / "core")
    (ROOT / "core/UPSTREAM_COMMIT").write_text(f"jackotom/hongguo-drama {new}\n")
    sh("git", "add", "core/upstream", "core/UPSTREAM_COMMIT", "HongGuo/Resources/hgcore.js", cwd=ROOT)
    names = "、".join(pathlib.Path(f).name for f in files)
    sh("git", "commit", "-qm", f"fix(取源): 同步上游 hongguo-drama {new[:7]}（{subject}）——改动 {names}；本地补丁 {len(PATCHES)} 处已保留；实测取源 {ok}/{total}", cwd=ROOT)
    print(f"✅ 已同步并提交（本地），实测 {ok}/{total}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
