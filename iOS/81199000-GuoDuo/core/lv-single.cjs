// GuoDuo 外层补丁（2026-12-02）：照绿果 lvguo-core 59c02cc 的 single 播放路线
// （core/src/upstream/content.rs register_mini_reel_device_at + mini_reel_single，GPL-3.0）。
// 红果 12-02 起：旧 JS 注册出来的匿名设备取片源一律 HTTP 200 空包，V5 播放签名也要带真 X-Argus / X-Ladon。
// 这里：1) 按绿果的字段重新注册播放设备（小米 14 画像、tt_data 加密、Gorgon 签名、注册后 app_alert_check 激活）；
//       2) 用 /novel/player/video_model/v1/ 单集接口 + V5(含 Argus/Ladon) 取片源；
//       3) 返回结构对齐上游 fetchAppPlayUrl 的解析入口，交给原有清洗逻辑。
// 算法复用上游 playback-signature.js / playback-v5.js / app-source.js 已有实现，不改 upstream/ 文件。
const crypto = require('node:crypto');
const { gzipSync, gunzipSync } = require('node:zlib');
const { signPlaybackV5: signRaw } = require('./upstream/playback-v5.js');
const { Argus, Ladon } = require('./upstream/playback-signature.js');
const appSource = require('./upstream/app-source.js');

const LICENSE_ID = 1611921764n;
const UA = 'com.phoenix.read/73932 (Linux; U; Android 14; zh_CN; 23127PN0CC; Build/UKQ1.230804.001; Cronet/TTNetVersion:8d40f833 2026-03-03 QuicVersion:21ac1950 2025-11-18)';
const PLAY_UA = 'com.phoenix.read/73932 (Linux; U; Android 12; zh_CN_#Hans; PGT-AN10; Build/V417IR;tt-ok/3.12.13.20)';
const SINGLE_ENDPOINT = 'https://api5-normal-sinfonlinea.fqnovel.com/novel/player/video_model/v1/';
// 绿果 1.1.8（1b02b38）新增并设为首选的 video_tab 路线：GET、无 body、video_platform=1024
const VIDEO_TAB_ENDPOINT = 'https://api5-normal-sinfonlinea.fqnovel.com/reading/bookapi/video_tab/video_model/v1/';
const VIDEO_TAB_UA = 'com.phoenix.read/73932 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3; Cronet/TTNetVersion:04657795 2026-01-23 QuicVersion:c67e9834 2025-09-08)';
const REGISTER_HOSTS = ['https://log5-applog-lf.fqnovel.com', 'https://log5-applog.fqnovel.com', 'https://log0-applog-lf.fqnovel.com'];
const KDF_SALT = Buffer.from('4dd4c2e6b83162090e52b3c7a6733ba41cb2462b829ab58a196b39db57177524f49baf7f08e8d68d26a72e37c1a95a2f1f05a51892aef2949732b62a38aadd58', 'hex');
const TT_MAGIC = Buffer.from([0x74, 0x63, 5, 0x10, 0, 0]);
const IDENTITY_TTL = 2 * 3600 * 1000;

function queryParam(query, name) {
  for (const part of query.split('&')) {
    const at = part.indexOf('=');
    const key = decodeURIComponent(at < 0 ? part : part.slice(0, at));
    if (key === name) return decodeURIComponent((at < 0 ? '' : part.slice(at + 1)).replace(/\+/g, ' '));
  }
  return '';
}

// V5 播放签名 + 真 Argus / Ladon（对应绿果 sign/v5.rs 末尾补签）。
function signPlaybackV5(input) {
  const signed = signRaw(input);
  const query = signed.url.split('?')[1] || '';
  const ts = BigInt(signed.headers['x-khronos']);
  const aidText = queryParam(query, 'aid');
  const aid = /^\d+$/.test(aidText) ? BigInt(aidText) : 1967n;
  const body = input.body;
  const stub = body && body.length ? crypto.createHash('md5').update(body).digest('hex') : '';
  const rand = crypto.randomBytes(4).readUInt32LE();
  const nonce = crypto.randomBytes(2).readUInt16LE();
  return {
    ...signed,
    // 头部齐全度对齐绿果 sign_mobile_v5：x-gorgon / x-xs-from-web / Content-Type 上游 JS 也没发。
    headers: {
      ...signed.headers,
      'x-gorgon': appSource.signRaw.xGorgon(query, body && body.length ? body : null, Number(ts), nonce),
      'x-argus': Argus.sign(query, stub, ts, aid, LICENSE_ID, queryParam(query, 'device_id'), queryParam(query, 'iid'), rand),
      'x-ladon': Ladon.encrypt(ts, LICENSE_ID, aid, crypto.randomBytes(4)),
      'x-xs-from-web': '0',
      'Content-Type': 'application/json; charset=utf-8',
    },
  };
}

function ttEncrypt(plain, seed) {
  const z = gzipSync(plain, { level: 9 });
  Buffer.from([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0]).copy(z, 0);
  const derived = crypto.createHash('sha512').update(Buffer.concat([crypto.createHash('sha512').update(seed).digest(), KDF_SALT])).digest();
  const msg = Buffer.concat([crypto.createHash('sha512').update(z).digest(), z]);
  const c = crypto.createCipheriv('aes-128-cbc', derived.subarray(0, 16), derived.subarray(16, 32));
  return Buffer.concat([TT_MAGIC, seed, c.update(msg), c.final()]);
}

function ttDecrypt(raw) {
  const seed = raw.subarray(6, 38);
  const derived = crypto.createHash('sha512').update(Buffer.concat([crypto.createHash('sha512').update(seed).digest(), KDF_SALT])).digest();
  const d = crypto.createDecipheriv('aes-128-cbc', derived.subarray(0, 16), derived.subarray(16, 32));
  const plain = Buffer.concat([d.update(raw.subarray(38)), d.final()]);
  return gunzipSync(plain.subarray(64));
}

function formEncode(pairs) {
  return [...pairs].sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0))
    .map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`.replace(/%20/g, '+')).join('&');
}

function firstStr(obj, keys) {
  for (const key of keys) {
    const v = obj?.[key];
    if (typeof v === 'string' && v) return v;
    if (typeof v === 'number' && Number.isSafeInteger(v)) return String(v);
  }
  return '';
}

// 走 axios：App 内是 shims/axios.cjs（Native.request），node 自测是真 axios。二进制收发都用 arraybuffer。
async function httpRaw(url, { method = 'GET', headers = {}, body, signal, timeoutMs = 10000 } = {}) {
  const axios = require('axios');
  const r = await axios({ url, method, headers, data: body, signal, timeout: timeoutMs, responseType: 'arraybuffer',
    validateStatus: () => true, maxRedirects: 0, decompress: true, transformResponse: [d => d] });
  return { status: r.status, body: Buffer.from(r.data || []) };
}

async function registerAt(base, signal) {
  const cdid = crypto.randomUUID();
  const clientudid = crypto.randomUUID();
  const openudid = crypto.randomUUID().replace(/-/g, '').slice(0, 16);
  const stamp = Date.now();
  const payload = Buffer.from(JSON.stringify({
    magic_tag: 'ss_app_log',
    header: {
      aid: 8662, access: 'wifi', app_version: '7.3.9.32', app_version_minor: '7.3.9.32', channel: 'xiaomi_8662_64',
      device_brand: 'Xiaomi', device_manufacturer: 'Xiaomi', device_model: '23127PN0CC', device_category: 'phone', device_platform: 'android',
      os: 'Android', os_api: 34, os_version: '14', density_dpi: 460, display_density: 'xxxhdpi', resolution: '2670x1200',
      language: 'zh', timezone: 8, tz_name: 'Asia/Shanghai', tz_offset: 28800, region: 'CN', package: 'com.phoenix.read',
      version_code: 73932, manifest_version_code: 73932, update_version_code: 73932, apk_first_install_time: stamp,
      cdid, clientudid, openudid, cpu_abi: 'arm64-v8a', display_name: '红果免费短剧',
      sdk_version: '3.7.2', sdk_target_version: 29, sdk_flavor: 'china', guest_mode: 0, is_system_app: 0, not_request_sender: 0, oaid_may_support: true,
      ipv6_list: [], sim_serial_number: [], device_id: '0', install_id: '0', req_id: clientudid,
      oaid: { req_id: cdid, hw_id_version_code: '0', take_ms: '6', is_track_limited: 'false', query_times: '1', id: cdid, time: String(stamp - 200) },
      custom: { is_android_fold: 0, filter_warn: 0, web_ua: '', is_android_pad: 0, client_ipv4: '' },
    },
    _gen_time: stamp,
  }));
  const body = ttEncrypt(payload, crypto.randomBytes(32));
  const ts = Math.floor(stamp / 1000);
  const query = formEncode([
    ['channel', 'xiaomi_8662_64'], ['cdid', cdid], ['openudid', openudid], ['version_code', '73932'], ['version_name', '7.3.9.32'],
    ['device_platform', 'android'], ['os', 'android'], ['ssmix', 'a'], ['device_type', '23127PN0CC'], ['device_brand', 'Xiaomi'],
    ['language', 'zh'], ['os_api', '34'], ['os_version', '14'], ['manifest_version_code', '73932'], ['resolution', '1200*2670'],
    ['dpi', '460'], ['update_version_code', '73932'], ['host_abi', 'arm64-v8a'], ['dragon_device_type', 'phone'], ['pv_player', '73932'],
    ['compliance_status', '0'], ['need_personal_recommend', '1'], ['player_so_load', '1'], ['is_android_pad_screen', '0'],
    ['tt_data', 'a'], ['ts', String(ts)], ['_rticket', String(stamp)], ['package', 'com.phoenix.read'],
  ]);
  const le = Buffer.alloc(4); le.writeUInt32LE(ts >>> 0);
  const nonce = crypto.randomBytes(2).readUInt16LE();
  const headers = {
    'User-Agent': UA, 'Content-Type': 'application/octet-stream;tt-data=a', Accept: 'application/json; charset=utf-8,application/x-protobuf',
    'Content-Encoding': 'gzip', 'X-Tt-Request-Tag': 't=0;n=1', 'Log-Encode-Type': 'gzip', Lc: '102', 'Sdk-Version': '2',
    'Passport-Sdk-Version': '60755', 'Passport-Sdk-Settings': 'device_transfer_s_0,device_transfer_ab_1', 'X-SS-DP': '8662',
    'X-Vc-Bdturing-Sdk-Version': '4.0.3.cn', 'X-Tt-Store-Region': 'cn', 'X-Tt-Store-Region-Src': 'did',
    'X-Khronos': String(ts), 'X-Argus': le.toString('base64'), 'X-SS-Req-Ticket': String(stamp),
    'X-SS-STUB': crypto.createHash('md5').update(body).digest('hex'), 'X-Gorgon': appSource.signRaw.xGorgon(query, body, ts, nonce),
  };
  const r = await httpRaw(`${base}/service/2/device_register/?${query}`, { method: 'POST', headers, body, signal });
  if (r.status !== 200) throw new Error(`播放设备注册返回 HTTP ${r.status}`);
  const raw = r.body.subarray(0, 6).equals(TT_MAGIC) ? ttDecrypt(r.body) : r.body;
  const p = JSON.parse(raw.toString('utf8'));
  const did = firstStr(p, ['device_id_str', 'device_id']);
  const iid = firstStr(p, ['install_id_str', 'install_id']);
  if (!did || !iid || did === '0' || iid === '0') throw new Error('播放设备注册未返回有效身份');
  const act = `https://log5-applog-lf.fqnovel.com/service/2/app_alert_check/?aid=8662&app_name=novelread&channel=xiaomi_8662_64&device_id=${did}&iid=${iid}&device_platform=android&os=android&version_code=73932&version_name=7.3.9.32&_rticket=${Date.now()}`;
  await httpRaw(act, { headers: { 'User-Agent': UA }, signal }).catch(() => {});
  return { device_id: did, install_id: iid, cdid, openudid, egdi: firstStr(p, ['klink_egdi', 'egdi']), at: Date.now() };
}

let identity = null;
let store = null; // 宿主可挂 { load(): obj|null, save(obj) } 跨启动复用身份（同电视版 2 小时）
function setSingleIdentityStore(s) { store = s || null; }

async function getIdentity(signal, fresh) {
  if (!fresh) {
    if (!identity && store) { try { identity = store.load(); } catch (_) { identity = null; } }
    if (identity?.device_id && Date.now() - (identity.at || 0) < IDENTITY_TTL) return identity;
  }
  let last;
  for (const host of REGISTER_HOSTS) {
    try {
      identity = await registerAt(host, signal);
      try { store?.save(identity); } catch (_) { /* 存不下不影响本次 */ }
      return identity;
    } catch (e) { last = e; if (signal?.aborted) throw e; }
  }
  throw Object.assign(new Error(last?.message || '播放设备注册失败'), { code: 'DEVICE_REGISTRATION_FAILED' });
}

// 播放请求公共 query（逐字照绿果 mini_reel_v5_query，荣耀 7.4.3.32 画像）
function v5Query(dev) {
  const values = {
    device_platform: 'android', os: 'android', ssmix: 'a', cdid: dev.cdid, channel: 'vivo_8662_64', aid: '8662', app_name: 'novelread',
    version_code: '74332', version_name: '7.4.3.32', manifest_version_code: '74332', update_version_code: '74332', resolution: '1920*1080', dpi: '280',
    device_type: 'PGT-AN10', device_brand: 'HONOR', language: 'zh', os_api: '31', os_version: '12', ac: 'wifi', host_abi: 'arm64-v8a',
    dragon_device_type: 'phone', pv_player: '74332', compliance_status: '0', need_personal_recommend: '1', player_so_load: '1', is_android_pad_screen: '0',
    rom_version: 'V417IR+release-keys', iid: dev.install_id, device_id: dev.device_id,
  };
  if (dev.egdi) values.klink_egdi = dev.egdi;
  return values;
}

// 逐字照绿果 1.1.8 play_video_tab
async function requestVideoTab(vid, dev, signal) {
  const values = { ...v5Query(dev), video_id: String(vid), video_id_type: '0', device_level: '1', need_all_video_definition: 'true',
    need_mp4_align: 'false', use_os_player: 'false', video_platform: '1024', source: '0', from_video_id: '' };
  const s = signPlaybackV5({ base: VIDEO_TAB_ENDPOINT, values, body: null, now: Date.now() });
  const headers = { 'User-Agent': VIDEO_TAB_UA, Accept: 'application/json' };
  for (const [k, v] of Object.entries(s.headers)) if (!/^(content-type|x-ss-stub)$/i.test(k)) headers[k] = v;
  const r = await httpRaw(s.url, { method: 'GET', headers, signal });
  const text = r.body.toString('utf8');
  if (r.status !== 200) throw Object.assign(new Error(`video_tab HTTP ${r.status}`), { code: `HTTP_${r.status}` });
  if (!text.trim()) throw Object.assign(new Error('video_tab 返回空响应'), { code: 'EMPTY_RESPONSE' });
  const json = JSON.parse(text);
  if (json?.code != null && String(json.code) !== '0') throw Object.assign(new Error(`video_tab code=${json.code} ${json.message || ''}`), { code: 'BAD_RESPONSE' });
  const data = json?.data || {};
  const multi = data.video_model_data?.[String(vid)];
  if (multi && typeof multi === 'object' && multi.video_model != null) return multi;
  if (data.video_model != null || data.video_list != null) return data;
  throw Object.assign(new Error('video_tab 缺少本集播放模型'), { code: 'BAD_RESPONSE' });
}

async function requestSingle(vid, dev, signal) {
  const payload = JSON.stringify({
    biz_param: { detail_page_version: 0, device_level: 1, need_all_video_definition: true, need_mp4_align: false, use_os_player: false, use_server_dns: false, video_platform: 3 },
    video_id: String(vid),
  });
  const body = gzipSync(Buffer.from(payload));
  // 逐字照绿果 mini_reel_v5_query（播放请求用荣耀 7.4.3.32 画像，egdi 进 query，不进 header）。
  const values = {
    device_platform: 'android', os: 'android', ssmix: 'a', cdid: dev.cdid, channel: 'vivo_8662_64', aid: '8662', app_name: 'novelread',
    version_code: '74332', version_name: '7.4.3.32', manifest_version_code: '74332', update_version_code: '74332', resolution: '1920*1080', dpi: '280',
    device_type: 'PGT-AN10', device_brand: 'HONOR', language: 'zh', os_api: '31', os_version: '12', ac: 'wifi', host_abi: 'arm64-v8a',
    dragon_device_type: 'phone', pv_player: '74332', compliance_status: '0', need_personal_recommend: '1', player_so_load: '1', is_android_pad_screen: '0',
    rom_version: 'V417IR+release-keys', iid: dev.install_id, device_id: dev.device_id,
  };
  if (dev.egdi) values.klink_egdi = dev.egdi;
  const s = signPlaybackV5({ base: SINGLE_ENDPOINT, values, body, now: Date.now() });
  const headers = { 'User-Agent': PLAY_UA, Accept: 'application/json', 'Content-Encoding': 'gzip', ...s.headers };
  const r = await httpRaw(s.url, { method: 'POST', headers, body, signal });
  const text = r.body.toString('utf8');
  if (r.status !== 200) throw Object.assign(new Error(`single HTTP ${r.status}`), { code: `HTTP_${r.status}` });
  if (!text.trim()) throw Object.assign(new Error('single 返回空响应'), { code: 'EMPTY_RESPONSE' });
  const json = JSON.parse(text);
  if (json?.code !== 0 || !json?.data) throw Object.assign(new Error(`single code=${json?.code} ${json?.message || ''}`), { code: 'BAD_RESPONSE' });
  return json.data;
}

// 取单集原始 video_model（data 字段）。同绿果 1.1.8：video_tab 优先、single 兜底；空包换新设备再试一次。
async function fetchOneRoute(fn, vid, signal, fresh) {
  let dev = await getIdentity(signal, fresh);
  try { return await fn(vid, dev, signal); } catch (e) {
    if (e.code !== 'EMPTY_RESPONSE' || fresh) throw e;
    dev = await getIdentity(signal, true);
    return fn(vid, dev, signal);
  }
}
async function fetchSingleVideoModel(vid, { signal, fresh = false, route = 'videotab' } = {}) {
  return fetchOneRoute(route === 'single' ? requestSingle : requestVideoTab, vid, signal, fresh);
}

// spade_a → 内容密钥，逐字照上游 app-source.js deriveContentKey（未导出，复制一份）。
function deriveContentKey(value) {
  const raw = Buffer.from(String(value || '').replace(/-/g, '+').replace(/_/g, '/'), 'base64');
  if (raw.length < 3) throw new Error('spade_a too short');
  let v8 = Math.min(raw.length - (raw[0] ^ raw[1] ^ raw[2]) + 47, raw.length - 1);
  if (v8 < 33) throw new Error('spade_a key length invalid');
  const work = Buffer.from(raw.subarray(1, 1 + v8)); let a = 85; let b = 246;
  for (let i = 0; i < v8; i += 1) {
    const old = work[i]; const previous = i & 1 ? a : b;
    if (i & 1) a = old; else b = old;
    const pop = i.toString(2).split('1').length - 1;
    work[i] = (-21 - pop + (previous ^ old)) & 255;
  }
  const hex = work.subarray(1, 33).toString('ascii');
  if (!/^[0-9a-f]{32}$/i.test(hex)) throw new Error('App 视频密钥格式无效');
  return hex.toLowerCase();
}

const MEDIA_DOMAINS = ['qznovelvod.com', 'fqnovelvod.com', 'douyinvod.com'];
function mediaUrl(value) {
  if (typeof value !== 'string' || !value) return '';
  try {
    const u = new URL(value.replace(/\\\//g, '/').replace(/\\u0026/g, '&').replace(/&amp;/g, '&'));
    if (u.protocol !== 'https:' || !MEDIA_DOMAINS.some(d => u.hostname === d || u.hostname.endsWith(`.${d}`))) return '';
    return u.href;
  } catch (_) { return ''; }
}

// single 路线取一集的全部可播档位，返回形状同上游 fetchAppPlayUrl：{ ...variants[0], variants }。
// 同绿果 1.1.8：video_tab 优先；出错或只给了播不了的编码（如 ByteVC2）就换 single 路线
async function fetchSinglePlay(vid, options = {}) {
  const errs = [];
  for (const route of ['videotab', 'single']) {
    try { return parseVariants(vid, await fetchSingleVideoModel(vid, { ...options, route })); } catch (e) {
      if (options.signal?.aborted) throw e;
      errs.push(e);
    }
  }
  const last = errs[errs.length - 1];
  throw Object.assign(new Error(errs.map(e => e.message).join('；')), { code: last?.code || 'NO_COMPATIBLE_SOURCE' });
}

function parseVariants(vid, data) {
  const vm = typeof data.video_model === 'string' ? JSON.parse(data.video_model) : data.video_model;
  const variants = [];
  for (const item of Object.values(vm?.video_list || {})) {
    const meta = item?.video_meta || {};
    const codecRaw = String(meta.codec_type || item?.codec_type || '').toLowerCase();
    const codec = ['h264', 'avc', 'avc1'].includes(codecRaw) ? 'h264' : ['hevc', 'h265', 'hvc1', 'hev1', 'bytevc1'].includes(codecRaw) ? 'hevc' : '';
    if (!codec) continue; // ByteVC2 等播放器不支持的编码跳过
    const enc = item.encrypt_info || {};
    const spade = enc.spade_a || item.spade_a;
    if (!spade && ![false, 0, '0', 'false'].includes(enc.encrypt ?? item.encrypt)) continue;
    let contentKey = null;
    try { contentKey = spade ? deriveContentKey(spade) : null; } catch (_) { continue; }
    const width = Number(meta.vwidth || item.vwidth) || 0, height = Number(meta.vheight || item.vheight) || 0;
    const url = [item.main_url, item.backup_url, ...(Array.isArray(item.backup_url_list) ? item.backup_url_list : [])].map(mediaUrl).find(Boolean);
    if (!url) continue;
    variants.push({ url, contentKey, codec, source: 'app-single', vid: String(vid), userAgent: PLAY_UA,
      quality: width && height ? `${Math.min(width, height)}p` : String(meta.definition || ''), width, height,
      bitrate: Number(meta.bitrate || item.bitrate) || 0 });
  }
  if (!variants.length) throw Object.assign(new Error('single 未返回可播片源'), { code: 'NO_COMPATIBLE_SOURCE' });
  variants.sort((a, b) => Math.min(b.width, b.height) - Math.min(a.width, a.height) || (a.codec === 'h264' ? -1 : 1));
  return { ...variants[0], variants };
}

module.exports = { signPlaybackV5, fetchSingleVideoModel, fetchSinglePlay, setSingleIdentityStore, _test: { ttEncrypt, ttDecrypt, formEncode, deriveContentKey } };
