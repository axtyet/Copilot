import { Buffer } from 'buffer/';
import { browseList, catalogCover } from './upstream/hongguo-app-catalog.js';
import { searchApp } from './upstream/hongguo-app-search.js';
import { fetchAppPlayUrl, signedMetadataRequest, freshMetadataDevice, requestJson } from './upstream/app-source.js';
import { getPlaybackDevice, setIdentityStore } from './upstream/playback-device.js';
import { website, parseDetail } from './upstream/public.js';
import { parsePage, toSeconds, cleanControl, setDeviceIdentityFile, MAX_TEXT_LEN, BASE_URL, COMMENT_PATH, USER_AGENT } from './upstream/danmaku.js';
import * as dmSign from './upstream/danmaku-sign.js';
import axios from './shims/axios.cjs';
import { fetchPublicDetails } from './upstream/public-details.js';
import { createAccountService } from './upstream/account-session.js';
import * as xifan from './upstream/xifan.js';
import { fetchSinglePlay, setSingleIdentityStore } from './lv-single.cjs';
import * as hema from './upstream/hema.js';
import { fetchPublicFallback } from './web-fallback.cjs';
import * as accountFeed from './account-feed.cjs';
import * as catalogMore from './catalog-more.cjs';
import * as authors from './authors.cjs';

// 搜索结果跟搜索词沾不沾边：剧名 / 简介 / 分类里有整个词或任意连着的两个字（纯字母数字的片段太容易碰巧撞上，不算）；演员名等在卡片别的字段里，只认整个词
const squash = x => String(x || '').replace(/[\s·]/g, '').toLowerCase();
function searchHit(r, card, keyword) {
  const key = squash(keyword);
  if (!key) return true;
  const videos = card?.video_data || [];
  const text = squash([r.series_title, r.description, ...videos.map(v => v?.category_schema)].join(' '));
  const chars = [...key];
  if (text.includes(key) || chars.some((c, i) => i + 1 < chars.length && /[^\x00-\x7f]/.test(c + chars[i + 1]) && text.includes(c + chars[i + 1]))) return true;
  // 纯字母数字会碰巧撞上卡片里的图片地址、编号，不查别的字段
  return /[^\x00-\x7f]/.test(key) && squash(JSON.stringify(card || {})).includes(key);
}
// 拼音 / 首字母（zongcai、bdzc）
const pinyinLike = q => /[a-z]/i.test(q) && /^[a-z\d\s·']+$/i.test(q);

const PLAYABLE = ['h264', 'avc', 'avc1', 'hevc', 'h265', 'hvc1', 'hev1', 'bytevc1'];
const APP_EMPTY_CODES = ['EMPTY_RESPONSE', 'ETIMEDOUT', 'ECONNABORTED', 'ERR_NETWORK'];
let appPlayDownUntil = 0;

const plain = e => ({ message: String(e?.message || e), code: e?.code || '' });
// 每个调用返回 Promise，结果统一回到原生 Native.done(callId, json)。
// 上游提示都按「扫码登录」写的；果多默认手机号登录，统一说「重新登录」
const relogin = m => typeof m === 'string' ? m.replace(/请重新扫码登录|请重新扫码/g, '请重新登录') : m;
function wrap(callId, task) {
  Promise.resolve().then(task).then(
    value => Native.done(callId, JSON.stringify({ ok: true, value: value && typeof value === 'object' && typeof value.error === 'string' ? { ...value, error: relogin(value.error) } : value ?? null })),
    error => { const e = plain(error); if (e && typeof e === 'object') e.message = relogin(e.message); Native.done(callId, JSON.stringify({ ok: false, error: e })); });
}
const unwrap = r => { if (r && r.success === false) throw Object.assign(new Error(r.error || '加载失败'), { code: r.code || '' }); return r; };
const controllers = new Map();
const sourceOf = id => String(id).startsWith('xifan:') ? xifan : String(id).startsWith('hema:') ? hema : null;

// 官方播放器同款请求体：count 200 + 服务端 cursor 续页（上游 requestWindow 固定 90 条且不带 cursor）。
// 服务端按匿名设备分档下发弹幕（实测同一集：105 / 135 / 216 / 577 条，同设备档位固定）。
// 首次用时拿当前这集第一窗试 5 个候选设备，留下给得最多的那个，钥匙串持久化。
let dmIdentity = null;
const dmRetried = new Set();
function newIdentity() { return { deviceId: dmSign.newDeviceId(), installId: dmSign.newDeviceId() }; }
function dmDevice() {
  if (dmIdentity) return dmIdentity;
  try { const v = JSON.parse(Native.kvGet('hg.danmaku.identity.v2') || 'null'); if (v?.deviceId && v?.installId) return (dmIdentity = v); } catch (_) {}
  return null;
}
async function calibrateDevice({ vid, bookId, duration, signal, force = false }) {
  if (!force && dmDevice()) return dmIdentity;
  const cands = [0, 1, 2, 3, 4].map(newIdentity);
  const counts = await Promise.all(cands.map(id => requestWindowWithCursor({ vid, bookId, start: 0, duration, cursor: '', signal, identity: id })
    .then(j => j.data.data_list.length).catch(() => -1)));
  const best = counts.indexOf(Math.max(...counts));
  if (counts[best] < 0) throw new Error('弹幕接口不可用');
  const picked = { ...cands[best], calibrated: counts };
  // 只有挑到真有弹幕的身份才记下；五个候选这一窗都是 0 条、或只是给某一集临时换身份（force）时只本次用，免得永远绑在一个拿不到弹幕的身份上
  if (!force && counts[best] > 0) { dmIdentity = picked; Native.kvSet('hg.danmaku.identity.v2', JSON.stringify(dmIdentity)); }
  return picked;
}
async function requestWindowWithCursor({ vid, bookId, start, duration, cursor, signal, identity }) {
  const stampMs = Date.now(), stamp = Math.floor(stampMs / 1000);
  const nonce = Buffer.from(Native.random(dmSign.NONCE_BYTES), 'base64');
  const { deviceId, installId } = identity || dmDevice();
  const rawQuery = dmSign.buildQuery({ stampMs, deviceId, installId });
  const body = { comment_source: 601, server_channel: 1000, group_id: vid, group_type: 30, comment_type: 20, sort: 1, count: 200,
    cursor: cursor || '', aid: 8662, compliance_status: 0,
    business_param: { book_id: bookId, start_offset_time: start, playlet_item_duration: duration, need_danmaku_guide_type: [1, 3, 4, 2] } };
  const r = await axios({ url: `${BASE_URL}${COMMENT_PATH(vid)}?${rawQuery}`, method: 'POST', data: JSON.stringify(body), signal, timeout: 15000,
    responseType: 'text', transformResponse: [d => d], maxRedirects: 0,
    headers: { 'User-Agent': USER_AGENT, Accept: 'application/json', 'X-XS-From-Web': '0', 'Sdk-Version': '2',
      'Content-Type': 'application/json; charset=utf-8', 'Comment-Source': '601', 'Server-Channel': '1000',
      ...dmSign.signCommentHeaders({ rawQuery, stamp, nonce }) } });
  const j = JSON.parse(r.data);
  if (String(j?.code) !== '0' || !Array.isArray(j?.data?.data_list)) throw new Error('弹幕接口响应无效');
  return j;
}

// 单集评论新接口（官方 App 同源：真昵称、真头像、回复数）。红果 7.4.5.32 反编译实证
// （kmp_video_comment/presenter/i0 initRequest + ku2/v）：comment_source=NovelItemComment(4)、server_channel=NovelItemList(18)、
// group_id=vid、group_type=SeriesVideo(30)、comment_type=NewItem(4)、sort=SmartHot(1)、count=10、
// business_param{need_count, book_id=剧 id, sort:"video_innerflow", …}。匿名设备 + 评论签名（同弹幕）就能拿到列表。
let cmtIdentity = null;
async function itemCommentsV2({ sid, vid, cursor = '', signal }) {
  const id = dmDevice() || (cmtIdentity ||= newIdentity());
  const stampMs = Date.now(), stamp = Math.floor(stampMs / 1000);
  const nonce = Buffer.from(Native.random(dmSign.NONCE_BYTES), 'base64');
  const rawQuery = dmSign.buildQuery({ stampMs, deviceId: id.deviceId, installId: id.installId });
  const body = { comment_source: 4, server_channel: 18, group_id: String(vid), group_type: 30, comment_type: 4, sort: 1, count: 20,
    aid: 8662, compliance_status: 0, ...(cursor ? { cursor } : {}),
    business_param: { need_count: true, book_id: String(sid), req_type: 0, sort: 'video_innerflow', is_last_episode: false } };
  const r = await axios({ url: `${BASE_URL}/novel/commentapi/comment/list/${encodeURIComponent(vid)}/v1/?${rawQuery}`, method: 'POST',
    data: JSON.stringify(body), signal, timeout: 15000, responseType: 'text', transformResponse: [d => d], maxRedirects: 0,
    headers: { 'User-Agent': USER_AGENT, Accept: 'application/json', 'X-XS-From-Web': '0', 'Sdk-Version': '2',
      'Content-Type': 'application/json; charset=utf-8', ...dmSign.signCommentHeaders({ rawQuery, stamp, nonce }) } });
  const j = JSON.parse(r.data), d = j?.data || {}, info = d.common_list_info || {};
  const list = Array.isArray(d.data_list) ? d.data_list : [];
  Native.log(`comment/list v2 code=${j?.code} n=${list.length} total=${info.total ?? ''}`);
  if (String(j?.code) !== '0') throw new Error('评论接口响应无效');
  const items = list.flatMap(e => {
    const c = e?.comment, common = c?.common || {}, base = common.user_info?.base_info || {}, stat = c?.stat || {};
    const text = cleanControl(common.content?.text || '');
    if (!text) return [];
    let ts = Number(common.create_timestamp) || 0; if (ts > 0 && ts < 1e11) ts *= 1000;
    return [{ author: cleanControl(base.user_name || '') || '红果用户', avatar: catalogMore.avatarUrl(base.user_avatar) || undefined,
      content: text, created_at: ts, likes: Number(stat.digg_count) || 0, replies: Number(stat.reply_count) || 0 }];
  });
  const next = typeof info.cursor === 'string' ? info.cursor : '';
  return { items, total: Number(info.total) || null, cursor: next, hasMore: info.has_more === true && !!next };
}

// 弹幕匿名标识需跨重启复用；钥匙串一条。
setDeviceIdentityFile('hg.danmaku.identity');
// 数据接口的设备身份同样跨启动复用：同一台设备每次启动都换一套新身份，
// 服务端会把同一个账号当成在多台陌生设备上使用。
const DEVICE_IDENTITY_KEY = 'hg.device.identity.v1';
setIdentityStore({
  load() { try { return JSON.parse(Native.kvGet(DEVICE_IDENTITY_KEY) || 'null'); } catch (_) { return null; } },
  save(identity) { try { Native.kvSet(DEVICE_IDENTITY_KEY, JSON.stringify(identity)); } catch (_) {} },
  clear() { try { Native.kvDel(DEVICE_IDENTITY_KEY); } catch (_) {} },
});
// single 路线（照绿果 1.1.7）的播放设备同样跨启动复用 2 小时，跟电视版一致。
const SINGLE_IDENTITY_KEY = 'hg.single.identity.v1';
setSingleIdentityStore({
  load() { try { return JSON.parse(Native.kvGet(SINGLE_IDENTITY_KEY) || 'null'); } catch (_) { return null; } },
  save(identity) { try { Native.kvSet(SINGLE_IDENTITY_KEY, JSON.stringify(identity)); } catch (_) {} },
});
// 钥匙串本身加密，safeStorage 只做透传。
const safeStorage = { isEncryptionAvailable: () => true, getSelectedStorageBackend: () => 'keychain',
  encryptString: s => Buffer.from(s, 'utf8'), decryptString: b => Buffer.from(b).toString('utf8') };
const account = createAccountService({ filePath: 'hg.account.session', safeStorage });
// 已登录时的红果 cookie（上游登录态原样存钥匙串 hg.account.session，透传加密 = 明文 JSON）
// 扫码登录拿到的是官网会话，没有绑定设备身份；账号读写要固定用同一台设备的身份。
let accountDeviceIdentity = null;
async function stableDeviceIdentity() {
  if (accountDeviceIdentity) return accountDeviceIdentity;
  try {
    const id = await getPlaybackDevice(requestJson);
    accountDeviceIdentity = { device_id: id.device_id, iid: id.iid, cdid: id.cdid };
  } catch (e) { console.log(`account identity unavailable: ${e?.message || e}`); }
  return accountDeviceIdentity;
}
async function accountCookie() {
  const st = await account.status().catch(() => null);
  if (!st?.signedIn) { accountFeed.useIdentity(null); return ''; }
  let saved; try { saved = JSON.parse(Native.kvGet('hg.account.session') || 'null'); } catch (_) { saved = null; }
  accountFeed.useIdentity(saved?.deviceId
    ? { device_id: saved.deviceId, iid: saved.installId, cdid: saved.cdid }
    : await stableDeviceIdentity());
  return String(saved?.cookie || '');
}
const phoneLogin = require('./phone-login.cjs');
async function phoneDone(r) {
  if (r.mfa) return { state: 'mfa', number: r.mfa.number, content: r.mfa.content };
  if (r.pending) return { state: 'pending' };
  const done = await account.completeWebLogin(r.cookie, { deviceId: r.device.device_id, installId: r.device.iid, cdid: r.device.cdid });
  return { state: done?.signedIn ? 'ok' : 'cancelled' };
}

// App 详情接口 video_detail/v1（stats 和全集列表共用）。
// 这个接口按匿名身份（iid/device_id）认人：部分随机身份每次都报 110001「未知异常」/101000，换个身份立刻好。
// 所以失败就换新身份重试（最多 6 个），并记住能用的那个，后面的请求直接用。
let detailDevice;
async function appVideoDetail(sid) {
  const body = { series_id: String(sid), biz_param: { caller_scene: 'single_col', detail_page_version: 0, from_video_id: '',
    need_all_video_definition: false, need_mp4_align: false, source: 4, video_id_type: 1 } };
  const deadline = Date.now() + 15000;
  let last = '';
  for (let n = 0; n < 6 && Date.now() < deadline; n += 1) {
    const s = signedMetadataRequest('/novel/player/video_detail/v1/', {}, body, detailDevice);
    let j = null;
    try { j = await requestJson(s.url, { method: 'POST', headers: s.headers, data: s.body }, Math.min(deadline, Date.now() + 8000)); }
    catch (err) { last = String(err?.code || err?.message || '网络错误').slice(0, 40); continue; }   // 网络问题不换身份
    if (j && Number(j.code) === 0 && j.data?.video_data) {
      const v0 = j.data.video_data.video_list?.[0];
      Native.log(`video_detail ok 第${n + 1}次 ep1赞=${v0?.digged_count ?? '-'} 评=${v0?.comment_count ?? '-'}`);
      return j.data.video_data;
    }
    last = String(j?.code ?? j?.Code ?? '空响应');
    detailDevice = freshMetadataDevice();
  }
  Native.log(`video_detail 失败 code=${last}`);
  throw Object.assign(new Error('App 剧集详情不可用'), { code: 'APP_DETAIL' });
}

// App 详情接口的分集列表（全集）；同 stats() 用的接口
async function appEpisodeList(sid) {
  const vd = await appVideoDetail(sid);
  if (String(vd.series_id_str || vd.series_id || sid) !== String(sid)) throw new Error('App 剧集详情不匹配');
  const list = (vd.video_list || []).filter(e => /^\d{1,30}$/.test(String(e.vid)));
  if (!list.length) throw Object.assign(new Error('App 分集列表为空'), { code: 'APP_DETAIL' });
  return { series_id: String(sid), series_title: String(vd.series_title || vd.title || '未命名短剧'),
    cover: String(vd.series_cover || vd.cover || ''), description: String(vd.series_intro || vd.abstract || ''),
    episodes: list.map((e, i) => ({ vid: String(e.vid), number: Number(e.vid_index) || i + 1 })) };
}

const normEpisodes = d => ({ series_id: String(d.series_id), series_title: String(d.series_title || '未命名短剧'),
  cover: d.cover || '', description: d.description || '',
  episodes: (d.episodes || []).map((e, i) => ({ vid: String(e.vid), number: Number(e.number || e.vid_index) || i + 1, locked: e.locked === true })) });

globalThis.HG = {
  browse(callId, category, page, genre) { wrap(callId, async () => {
    if (category === 'xifan' || category === 'hema') return unwrap(await (category === 'xifan' ? xifan : hema).browseList({ page, genre: genre || '' }));
    return unwrap(await browseList({ category, page, genre: genre || '' }));
  }); },
  // 粘贴红果分享链接/口令里的链接 → 剧集编号。只认 URL 参数与 /player/ 路径，不跟随跳转。
  resolveShare(callId, text) { wrap(callId, async () => {
    const m = String(text || '').match(/https?:\/\/[^\s<>"'，。）)]+/);
    if (!m) throw new Error('没有找到链接');
    let url = new URL(m[0]);
    for (let hop = 0; hop < 4; hop++) {
      const direct = url.searchParams.get('video_series_id') || url.searchParams.get('series_id');
      if (/^\d{1,30}$/.test(direct || '')) return { series_id: direct };
      const player = url.pathname.match(/^\/player\/(\d{1,30})(?:\/|$)/);
      if (player) return { series_id: player[1] };
      const scheme = url.searchParams.get('schemeParams');
      const vid = scheme && decodeURIComponent(scheme).match(/"video_id"\s*:\s*"(\d{1,30})"/);
      if (vid) return { series_id: vid[1] };
      const r = await (await import('./shims/axios.cjs')).default({ url: url.href, maxRedirects: 0, validateStatus: () => true, responseType: 'text', transformResponse: [d => d] });
      if (!r.headers?.location) break;
      url = new URL(r.headers.location, url);
    }
    throw new Error('无法从链接中识别红果剧集');
  }); },
  search(callId, keyword, page, cursor, source) { wrap(callId, async () => {
    if (source === 'xifan' || source === 'hema') return unwrap(await (source === 'xifan' ? xifan : hema).search(keyword, page));
    const res = await globalThis.HG.__searchCovered(keyword, page, cursor);
    if (Number(page) !== 1 || res.results?.length || !pinyinLike(String(keyword || '').trim())) return res;
    // 拼音按字面对不上中文剧名：先看联想，有剧直接给；只有中文词就拿第一个去搜；都没有才算没搜到
    const sug = await catalogMore.suggest({ query: keyword }).catch(e => { Native.log(`search 拼音联想失败 ${e.message}`); return null; });
    const direct = (sug?.items || []).filter(x => x.series_id);
    const word = (sug?.items || []).map(x => x.text).concat(sug?.results || []).find(x => /[\u4e00-\u9fff]/.test(x));
    // 翻页用的还是原来的拼音，接不上中文词的结果，所以只给第一页
    const more = word ? await globalThis.HG.__searchCovered(word, 1, '').catch(() => null) : null;
    const seen = new Set(), results = [];
    for (const r of [...direct.map(x => ({ series_id: x.series_id, series_title: x.text, cover: x.cover || '', episode_count: x.episodes || 0 })), ...(more?.results || [])])
      if (!seen.has(r.series_id)) { seen.add(r.series_id); results.push(r); }
    Native.log(`search 拼音「${keyword}」→ ${word || '无'}，${results.length} 部`);
    return { ...res, results, hasMore: false, nextPage: null };
  }); },
  async __searchCovered(keyword, page, cursor) {
    // 搜索结果封面：上游 appCover 把 HEIC 封面直接丢成空串 → 这里截一份原始返回，按 series_id 补成公开 JPEG（不改上游文件）
    const raw = new Map(), cards = new Map();
    const res = await searchApp(keyword, { page, cursor: cursor ? JSON.parse(cursor) : null, request: async (signed, deadline) => {
      const remaining = Math.max(1, deadline - Date.now());
      let payload;
      try { payload = await requestJson(signed.url, { method: 'GET', headers: signed.headers }, deadline, AbortSignal.timeout(remaining)); }
      catch (e) { throw Object.assign(new Error(e?.name === 'TimeoutError' || e?.name === 'AbortError' ? 'App 搜索超时' : 'App 搜索暂不可用'), { code: e?.code || 'APP_NETWORK' }); }
      const tabs = payload?.search_tabs || payload?.data?.search_tabs || [];
      for (const t of tabs) for (const c of t?.data || []) for (const v of c?.video_data || []) {
        if (v?.series_id) cards.set(String(v.series_id), c);
        if (v?.series_id && v?.cover && !raw.has(String(v.series_id))) raw.set(String(v.series_id), v.cover);
      }
      return payload;
    } });
    for (const r of res.results || []) if (!r.cover && raw.has(r.series_id)) r.cover = catalogCover(raw.get(r.series_id));
    // 没命中时接口会塞一批「猜你喜欢」：第 1 页没有一部跟搜索词沾边，就如实当作没搜到
    if (page === 1 && res.results?.length && !res.results.some(r => searchHit(r, cards.get(r.series_id), keyword))) {
      Native.log(`search 无命中，丢掉 ${res.results.length} 部兜底推荐`);
      return { ...res, results: [], hasMore: false, nextPage: null };
    }
    return res;
  },
  episodes(callId, sid) { wrap(callId, async () => {
    const other = sourceOf(sid);
    if (other) return normEpisodes(await other.fetchEpisodeList(String(sid)));
    // 2026-11-27 起官网剧集页 vid_list 只给前 3 集（accessible_episode_cnt=3），整部剧只剩 3 集；
    // 集列表改用 App 详情接口（全集），官网只补剧名 / 封面 / 简介；App 接口不可用再退回官网
    const web = await website(`/player/${sid}`).then(h => parseDetail(h, String(sid))).catch(e => { Native.log(`source eplist web err ${e.message}`); return null; });
    try {
      const app = await appEpisodeList(String(sid));
      if (app.episodes.length > (web?.episodes.length || 0)) {
        Native.log(`source eplist sid=${sid} app=${app.episodes.length} web=${web?.episodes.length ?? 'x'}`);
        return normEpisodes({ ...app, ...(web ? { series_title: web.series_title, cover: web.cover || app.cover, description: web.description || app.description } : {}),
          episodes: app.episodes });
      }
    } catch (e) { Native.log(`source eplist app err sid=${sid} ${e.code || ''} ${String(e.message).slice(0, 80)}`); if (!web) throw new Error('该剧集暂不可用，可能已下架'); }
    if (!web) throw new Error('剧集列表不可用');
    return normEpisodes(web);
  }); },
  // 只返回原生能播的编码；签名和 contentKey 原样透传，不改动。
  source(callId, vid, quality) {
    const controller = new AbortController(); controllers.set(callId, controller);
    wrap(callId, async () => {
      try {
        const other = sourceOf(vid);
        if (other) {
          const r = await other.fetchPlayUrlSingle(String(vid));
          if (!r.url) throw Object.assign(new Error(r.error || '片源不可用'), { code: r.locked ? 'LOCKED' : '' });
          return { vid: String(vid), variants: [{ url: r.url, contentKey: null, codec: 'h264', quality: '', userAgent: 'Mozilla/5.0', referer: '' }] };
        }
        // 红果 App 播放接口会回 HTTP 200 空包：2026-11-19 是随机四成失败，2026-11-23 起全线空包（上游 8.0 也修不回来，
        // 换官网网页播放器的公开兜底接口）。上游 8.0 内部已经轮换 6 个入口 + 节流换号，这里只再补 1 轮；
        // 仍是空包就记 5 分钟「App 不可用」，期间直接走官网兜底（完整一集 360P H.264，不加密），省掉每集 3~4 秒白等。
        let s, lastErr;
        // 2026-12-02 起先走 single 路线（照绿果 core 1.1.7：新注册画像 + 真 X-Argus/X-Ladon），失败再走上游老路线。
        try { s = await fetchSinglePlay(String(vid), { signal: controller.signal }); Native.log(`source single ok vid=${vid}`); }
        catch (e) { lastErr = e; Native.log(`source single fail vid=${vid} ${e.code || ''} ${String(e.message).slice(0, 80)}`); }
        if (!s && Date.now() >= appPlayDownUntil && !controller.signal.aborted) {
          for (let round = 0; round < 2 && !s; round++) {
            if (round) await new Promise(r => setTimeout(r, 600));
            if (controller.signal.aborted) break;
            // 要全部清晰度（1080P 到 360P）：原生按用户选的档位 / 网速挑，取一次源就够
            try { s = await fetchAppPlayUrl(String(vid), { quality: '720p', allowLowerQuality: true, signal: controller.signal }); }
            catch (e) {
              lastErr = e;
              if (!APP_EMPTY_CODES.includes(e?.code)) break;
              Native.log(`source retry vid=${vid} round=${round + 1} code=${e.code}`);
            }
          }
          if (s) appPlayDownUntil = 0;
          else if (APP_EMPTY_CODES.includes(lastErr?.code)) appPlayDownUntil = Date.now() + 5 * 60 * 1000;
        }
        if (!s && !controller.signal.aborted) {
          try { s = await fetchPublicFallback(String(vid), controller.signal); Native.log(`source web-fallback vid=${vid}`); }
          catch (e) { Native.log(`source web-fallback fail vid=${vid} ${e.code || ''} ${e.message}`); if (!lastErr) lastErr = e; }
        }
        if (!s) { Native.log(`source fail vid=${vid} code=${lastErr?.code || ''} reg=${lastErr?.registrationFailure || ''} net=${lastErr?.networkFailure || ''} biz=${lastErr?.businessCode || ''} http=${lastErr?.status || ''} ${String(lastErr?.message || '').slice(0, 120)}`); throw lastErr || new Error('取源失败'); }
        const playableOf = (src) => {
          const list = src.variants || [src];
          return { all: list, variants: list.filter(v => PLAYABLE.includes(String(v.codec).toLowerCase()))
            .map(v => ({ url: v.url, contentKey: v.contentKey || null, codec: v.codec, quality: v.quality || src.quality || '', userAgent: v.userAgent || src.userAgent || '', referer: v.referer || '',
              width: Number(v.width) || 0, height: Number(v.height) || 0, bitrate: Number(v.bitrate) || 0 })) };
        };
        let { all, variants } = playableOf(s);
        if (!variants.length && !controller.signal.aborted) {
          try {
            const fb = await fetchPublicFallback(String(vid), controller.signal);
            const r = playableOf(fb);
            if (r.variants.length) { Native.log(`source bytevc2-fallback vid=${vid}`); s = fb; ({ all, variants } = r); }
          } catch (e) { Native.log(`source bytevc2-fallback fail vid=${vid} ${e.code || ''} ${String(e.message).slice(0, 80)}`); }
        }
        if (!variants.length) throw Object.assign(new Error('本集只有 ByteVC2 编码，iOS 暂不支持'), { code: 'UNSUPPORTED_CODEC' });
        // 宽高：同一集各码流画幅一致，取第一条带尺寸的；推荐缓存靠它在下载前分横竖
        const sized = all.find(v => Number(v.width) > 0 && Number(v.height) > 0);
        return { vid: String(vid), variants, width: Number(sized?.width) || 0, height: Number(sized?.height) || 0 };
      } finally { controllers.delete(callId); }
    });
  },
  // 分时弹幕：服务端按 30 秒一窗下发，同一窗再用 cursor 续页；每页 200 条（官方播放器的上限），
  // 并带上本集真实时长（openhongguo 实测：时长给大了会白翻空窗）。一次把整集拉完再返回。
  danmaku(callId, sid, vid, startMs, durationMs) {
    const controller = new AbortController(); controllers.set(callId, controller);
    wrap(callId, async () => {
      try {
        const duration = Math.max(30000, Math.min(24 * 3600 * 1000, Number(durationMs) || 3600000));
        const pull = async (identity) => {
          let start = Math.max(0, Number(startMs) || 0), cursor = '', reported = 0;
          const out = [], seen = new Set();
          for (let page = 0; page < 60 && start < duration; page++) {
            const payload = await requestWindowWithCursor({ vid: String(vid), bookId: String(sid), start, duration, cursor, signal: controller.signal, identity })
              .catch(e => { if (out.length) return null; throw Object.assign(new Error('弹幕源暂不可用'), { code: 'DANMAKU_UNAVAILABLE', cause: e }); });
            if (!payload) break;
            const { items, nextMs, hasMore } = parsePage(payload, String(vid));
            for (const it of items) {
              const t = toSeconds(it.timeRaw); const text = cleanControl(it.text);
              if (t === null || !text || text.length > MAX_TEXT_LEN) continue;
              const key = `${t.toFixed(3)}|${text}`; if (seen.has(key)) continue; seen.add(key);
              out.push({ time: t, text, color: it.color, mode: it.mode, id: it.id, uid: it.uid, likes: it.likes });
            }
            try { reported = JSON.parse(payload?.data?.common_list_info?.cursor || '{}').danmaku_count || reported; } catch (_) {}
            if (!hasMore || nextMs === null || nextMs <= start) break;
            cursor = String(payload?.data?.common_list_info?.cursor || '');
            start = nextMs;
          }
          return { out, reported };
        };
        const args = { vid: String(vid), bookId: String(sid), duration, signal: controller.signal };
        let { out, reported } = await pull(await calibrateDevice(args));
        // 服务端按设备分档：已存的身份在这一集可能分到 0 条。整集空就临时换一批候选再试一次（每集只试一次，不覆盖已存身份）
        if (!out.length && !dmRetried.has(String(vid))) {
          dmRetried.add(String(vid));
          const r = await pull(await calibrateDevice({ ...args, force: true })).catch(() => null);
          if (r?.out.length) ({ out, reported } = r);
        }
        out.sort((a, b) => a.time - b.time);
        return { items: out, next: null, reported };
      } finally { controllers.delete(callId); }
    });
  },
  // App 剧集详情：每集评论数 / 点赞数，整剧追剧数 / 播放量（官网第 6 集以后不公开，只能走 App 签名接口）。
  stats(callId, sid) { wrap(callId, async () => {
    const vd = await appVideoDetail(sid);
    if (String(vd.series_id_str || vd.series_id || sid) !== String(sid)) throw new Error('剧集统计不匹配');
    const n = v => Number.isFinite(Number(v)) ? Number(v) : null;
    return { follows: n(vd.followed_cnt), plays: n(vd.series_play_cnt),
      episodes: (vd.video_list || []).map(e => ({ vid: String(e.vid), comments: n(e.comment_count), likes: n(e.digged_count) })) };
  }); },
  // 本集评论：App 接口（每集都能看、可翻页，同绿果TV）；App 接口失败再退官网公开页（只有前 5 集、最多 15 条）
  // 单集评论：登录了先走新接口（真昵称 / 头像，同官方 App）；拿不到退回旧接口。cursor 以 "c:" 开头 = 新接口的翻页
  comments(callId, sid, vid, offset, cursor) { wrap(callId, async () => {
    if (!Number(offset) || cursor) {
      try {
        const r = await itemCommentsV2({ sid, vid, cursor: cursor || '' });
        if (r.items.length || cursor) return { total: r.total, items: r.items, next: r.hasMore ? 1 : 0, hasMore: r.hasMore, cursor: r.cursor, source: 'app-v2' };
      } catch (e) { Native.log(`comment/list v2 err ${String(e.message || '').slice(0, 40)}`); if (cursor) return { total: null, items: [], hasMore: false }; }
    }
    try { return await catalogMore.episodeComments({ sid, vid, offset }); } catch (e) { if (Number(offset) > 0) throw e; }
    const d = unwrap(await fetchPublicDetails(String(sid), String(vid), { reviewsLimit: 15 }));
    return { total: d.episode_reviews?.total ?? null, items: (d.episode_reviews?.items || []).slice(0, 15),
      episodeLikes: d.episode_like_count ?? null, favorites: d.favorite_count ?? null };
  }); },
  accountStatus(callId) { wrap(callId, () => account.status()); },
  accountStartLogin(callId) { wrap(callId, () => account.startLogin()); },
  accountPollLogin(callId, id) { wrap(callId, () => account.pollLogin(id)); },
  accountCancelLogin(callId, id) { wrap(callId, () => account.cancelLogin?.(id)); },
  accountLogout(callId) { wrap(callId, () => { phoneLogin.cancel(); accountFeed.useIdentity(null); return account.logout(); }); },
  // 手机号 + 验证码登录（照绿果TV）：发码 → 登录 →（风控时）上行短信验证
  accountPhoneSend(callId, phone) { wrap(callId, () => phoneLogin.sendCode(phone)); },
  accountPhoneLogin(callId, code) { wrap(callId, async () => phoneDone(await phoneLogin.login(code))); },
  accountPhoneVerify(callId) { wrap(callId, async () => phoneDone(await phoneLogin.verifyMFA())); },
  accountPhoneCancel(callId) { wrap(callId, () => phoneLogin.cancel()); },
  accountHistory(callId, refresh) { wrap(callId, () => account.history({ refresh: !!refresh })); },
  // 官方榜单全集（分区 × 榜：推荐 / 热播 / 新剧 / 热搜 / 必看 / 收藏…）；第 1 页带回榜单目录
  rank(callId, zone, board, offset, session) { wrap(callId, () => catalogMore.rank({ zone, board, offset, session })); },
  // 找剧：类型 / 排序（最新上架）/ 上新时间 / 题材 / 人设 / 背景 / 男女频；select 是 JSON 字符串
  find(callId, select, offset, session) { wrap(callId, () => catalogMore.find({ select: JSON.parse(select || '{}'), offset, session })); },
  suggest(callId, query) { wrap(callId, () => catalogMore.suggest({ query })); },
  // 联想里没带封面的剧名：用这个剧名搜一次，取同名那部的编号 + 封面（UI 逐行懒加载、有缓存）
  suggestCover(callId, title) { wrap(callId, async () => {
    const t = String(title || '').trim();
    const res = await globalThis.HG.__searchCovered(t, 1, '');
    const norm = x => String(x || '').replace(/[\s《》“”"'、，,。.!！?？:：·（）()\[\]【】-]/g, '');
    const hit = (res.results || []).find(r => norm(r.series_title) === norm(t)) || null;
    return hit && hit.cover ? { series_id: hit.series_id, cover: hit.cover, episode_count: hit.episode_count || 0 } : {};
  }); },
  seriesInfo(callId, sid) { wrap(callId, () => catalogMore.info({ sid })); },
  seasons(callId, sid, album) { wrap(callId, () => catalogMore.seasons({ sid, album })); },
  reviews(callId, sid, offset) { wrap(callId, () => catalogMore.reviews({ sid, offset })); },
  // 登录保活：每天碰一次官网账号接口，服务端续期的 Set-Cookie 写回钥匙串（同绿果TV 心跳，网页登录态走网页接口）
  accountKeepAlive(callId) { wrap(callId, async () => {
    const st = await account.status().catch(() => null);
    if (!st?.signedIn) return { signedIn: false };
    let saved; try { saved = JSON.parse(Native.kvGet('hg.account.session') || 'null'); } catch (_) { saved = null; }
    if (!saved?.cookie) return { signedIn: false };
    if (saved.deviceId) {
      accountFeed.useIdentity({ device_id: saved.deviceId, iid: saved.installId, cdid: saved.cdid });
      try { await accountFeed.profile({ cookie: saved.cookie }); return { signedIn: true }; }
      catch (e) { if (e.code === 'SESSION_EXPIRED') { await account.logout().catch(() => {}); return { signedIn: false, expired: true }; } return { signedIn: true }; }
    }
    const r = await accountFeed.keepAlive({ cookie: saved.cookie });
    if (r.expired) { await account.logout().catch(() => {}); return { signedIn: false, expired: true }; }
    if (r.cookie && r.cookie !== saved.cookie) Native.kvSet('hg.account.session', JSON.stringify({ ...saved, cookie: r.cookie }));
    return { signedIn: true, renewed: !!(r.cookie && r.cookie !== saved.cookie) };
  }); },
  // 红果首页「推荐」流：登录了带 cookie = 账号个性化推荐；没登录也能拿到通用推荐。
  forYou(callId, offset, session, channel) { wrap(callId, async () => {
    const cookie = await accountCookie();
    const r = await accountFeed.forYou({ cookie, offset, session, channel: channel || '16' });
    return { ...r, personal: !!cookie };
  }); },
  // 完整云端观看记录（分页拉完，不止第一页）
  accountHistoryAll(callId) { wrap(callId, async () => {
    const cookie = await accountCookie();
    if (!cookie) return { signedIn: false, results: [] };
    return { signedIn: true, results: await accountFeed.historyAll({ cookie }) };
  }); },
  accountProfile(callId) { wrap(callId, async () => {
    const cookie = await accountCookie();
    if (!cookie) return { signedIn: false };
    return { signedIn: true, ...(await accountFeed.profile({ cookie })) };
  }); },
  accountReservations(callId) { wrap(callId, async () => {
    const cookie = await accountCookie();
    if (!cookie) return { signedIn: false, results: [] };
    return { signedIn: true, results: await accountFeed.reservations({ cookie }) };
  }); },
  // 云端收藏（红果 App 追剧书架）
  accountFavorites(callId) { wrap(callId, async () => {
    const cookie = await accountCookie();
    if (!cookie) return { signedIn: false, results: [] };
    return { signedIn: true, results: await accountFeed.favorites({ cookie }) };
  }); },
  // 收藏 / 观看进度写回官方账号（没登录直接回 signedIn:false，不报错）
  accountSetFavorite(callId, sid, add) { wrap(callId, async () => {
    const cookie = await accountCookie();
    if (!cookie) return { signedIn: false };
    return { signedIn: true, ...(await accountFeed.setFavorite({ cookie, sid, add: !!add })) };
  }); },
  // 作者（出品方）主页
  seriesAuthor(callId, sid) { wrap(callId, async () => {
    const cookie = await accountCookie().catch(() => '');
    if (cookie) try { return { signedIn: true, ...(await accountFeed.seriesPeople({ cookie, sid })) }; } catch (e) { Native.log?.(`account read 主创带登录失败，退回匿名：${e?.message || e}`); }
    // 匿名读到的关系永远是「没关注」，有账号时不能当真
    const r = await authors.ofSeries({ sid });
    if (cookie) for (const p of [r.author, ...r.cast]) if (p) delete p.followed;
    return { signedIn: !!cookie, ...r };
  }); },
  authorWorks(callId, uid, cursor) { wrap(callId, () => authors.works({ uid, cursor })); },
  authorProfile(callId, uid) { wrap(callId, async () => {
    const cookie = await accountCookie().catch(() => '');
    // 登录态读失败就退回匿名资料，页面照样能看
    if (cookie) try { return { signedIn: true, ...(await accountFeed.authorProfile({ cookie, uid })) }; } catch (e) { Native.log?.(`account read 作者资料带登录失败，退回匿名：${e?.message || e}`); }
    const r = await authors.profile({ uid });
    if (cookie) delete r.followed;
    return { signedIn: !!cookie, ...r };
  }); },
  authorFollow(callId, uid, follow) { wrap(callId, async () => {
    const cookie = await accountCookie();
    if (!cookie) return { signedIn: false };
    return { signedIn: true, ...(await accountFeed.followAuthor({ cookie, uid, follow: !!follow })) };
  }); },
  accountSetLike(callId, sid, vid, like) { wrap(callId, async () => {
    const cookie = await accountCookie();
    if (!cookie) return { signedIn: false };
    return { signedIn: true, ...(await accountFeed.setLike({ cookie, sid, vid, like: !!like })) };
  }); },
  accountReportProgress(callId, sid, vid, index, positionMs) { wrap(callId, async () => {
    const cookie = await accountCookie();
    if (!cookie) return { signedIn: false };
    return { signedIn: true, ...(await accountFeed.reportProgress({ cookie, sid, vid, index, positionMs })) };
  }); },
  // 发评论 / 弹幕（登录账号身份；文字只发给红果）
  postComment(callId, sid, vid, text) { wrap(callId, async () => {
    const cookie = await accountCookie();
    return accountFeed.addComment({ cookie, sid, vid, text });
  }); },
  // 手机扫电视登录码：扫码 → 确认（只把本机 cookie 发给红果）
  tvLoginScan(callId, text) { wrap(callId, async () => accountFeed.tvLoginScan({ cookie: await accountCookie(), text })); },
  tvLoginConfirm(callId, token, csrfToken, csrfTs) { wrap(callId, async () =>
    accountFeed.tvLoginConfirm({ cookie: await accountCookie(), token, csrf_token: csrfToken, csrf_ts: csrfTs })); },
  isLoginQR(callId, text) { wrap(callId, async () => ({ ok: !!accountFeed.parseLoginQR(text) })); },
  postDanmaku(callId, sid, vid, text, offsetMs) { wrap(callId, async () => {
    const cookie = await accountCookie();
    return accountFeed.addDanmaku({ cookie, sid, vid, text, offsetMs });
  }); },
  cancel(callId) { controllers.get(callId)?.abort(); },
};
globalThis.Buffer = Buffer;
Native.log('HG core ready');
