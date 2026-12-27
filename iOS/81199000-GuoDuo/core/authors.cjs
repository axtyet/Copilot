// 作者（出品方）主页：主创列表里找出品方、作者资料、全部作品。关注在 account-feed.cjs（要登录 cookie）。
const { signedMetadataRequest, requestJson } = require('./upstream/app-source.js');
const { catalogCover } = require('./upstream/hongguo-app-catalog.js');
const { avatarUrl } = require('./catalog-more.cjs');
const IDS = ['series_id', 'user_id', 'video_id', 'actor_id'];
const fail = (message, code) => Object.assign(new Error(message), { code });
const text = v => String(v ?? '').trim();
const uidOf = v => { const s = text(v); if (!/^\d{1,30}$/.test(s) || s === '0') throw fail('作者编号无效', 'APP_INPUT'); return s; };

async function call(path, query, body, what) {
  const s = signedMetadataRequest(path, query, body);
  const r = await requestJson(s.url, { method: body ? 'POST' : 'GET', headers: s.headers, data: s.body, preserveLargeIntegerFields: IDS }, Date.now() + 15000);
  if (Number(r?.code ?? -1) !== 0) throw fail(`${what}失败（${r?.code ?? '无返回'}）`, 'APP_BUSINESS');
  return r.data || {};
}

/** 「饰 乔韫」这类小字；导演、编剧就是职务名 */
function roleText(tag) {
  let list = tag?.sub_title_list;
  if (typeof list === 'string') try { list = JSON.parse(list); } catch (_) { list = []; }
  return Array.isArray(list) ? text(list.find(x => text(x?.text))?.text) : '';
}

/** 这部剧的出品方（没有就不带 author）和演职员；漫剧 / AI 剧里列的是角色，comic=true，同样有主页、能关注。
 *  followed 只有带登录态读的才准；接口没给关系就不带这一项 */
const GROUPS = ['主演', '配角', '客串', '参演', '导演', '编剧'];
const peopleQuery = sid => ({ series_id: uidOf(sid), list_type: '3', offset: '0', count: '30' });
async function ofSeries({ sid }) {
  return parsePeople(await call('/reading/user/celebrity/list/v1/', peopleQuery(sid), undefined, '主创读取'));
}
function parsePeople(d) {
  let author;
  const cast = [], seen = new Set();
  for (const g of d.main_creator_user_list || []) {
    const group = text(g.group_type);
    for (const u of g.ugc_user_infos || []) {
      const b = u.base_info || {}, id = text(b.user_id), name = text(b.user_name);
      if (!id || id === '0' || !name) continue;
      const rel = Number(u.user_relation?.relation_type) || 0;
      const person = { id, name, avatar: avatarUrl(b.expand_user_avatar || b.user_avatar) || '', ...(rel && { followed: [2, 4].includes(rel) }) };
      if (group.includes('出品')) { author ||= person; continue; }
      const old = seen.has(id) && cast.find(x => x.id === id);
      if (old) { if (!old.role.includes(group)) old.role += ` / ${group}`; continue; }   // 自导自演的只列一次
      seen.add(id);
      cast.push({ ...person, group, role: roleText(u.user_tag) || group, comic: !!u.user_expand?.comic_celebrity_id });
    }
  }
  const order = x => { const n = GROUPS.indexOf(x.group); return n < 0 ? GROUPS.length : n; };
  cast.sort((x, y) => order(x) - order(y));
  return { ...(author && { author }), cast };
}

/** 资料原文 → 界面用的几项；relation_type 1 没关系 / 2 已关注 / 3 对方关注了我 / 4 互相关注 */
function parseProfile(d) {
  const u = d?.ugc_user;
  if (!u) throw fail('作者资料为空', 'BAD_RESPONSE');
  const b = u.base_info || {}, r = u.user_relation || {}, num = v => Math.max(0, Number(v) || 0);
  return { name: text(b.user_name), avatar: avatarUrl(b.expand_user_avatar || b.user_avatar) || '', intro: text(b.description),
    fans: num(r.fans_num), likes: num(r.recv_digged_count), followed: [2, 4].includes(Number(r.relation_type)) };
}
async function profile({ uid }) {
  return parseProfile(await call('/reading/user/profile/get/v1/', { user_id: uidOf(uid) }, undefined, '作者资料读取'));
}

/** 「剧作」标签：可能直接带作品，也可能再分「全部 / …」子标签 */
function worksTab(d) {
  const tabs = d.tabs?.length ? d.tabs : d.hightlight ? [d.hightlight] : [];
  for (const t of tabs) for (const s of t.sub_tabs || []) if (text(s.name) === '剧作') return [Number(t.tab_type) || 0, Number(s.tab_type) || 0];
  const t = tabs.find(x => text(x.name) === '剧作');
  if (!t) return null;
  const s = (t.sub_tabs || []).find(x => text(x.name) === '全部') || t.sub_tabs?.[0];
  return [Number(t.tab_type) || 0, Number(s?.tab_type) || 0];
}

/** 全部作品，按 cursor 翻页；cursor 里带着第一页查到的标签 */
async function works({ uid, cursor }) {
  const id = uidOf(uid), path = `/novel/commentapi/user/profile/${id}/v1`;
  let tab, next = '';
  if (cursor) ({ tab, next } = JSON.parse(cursor));
  else tab = worksTab(await call(path, {}, { aid: 8662, comment_source: 1506, extra_param: { enter_source: '12' }, locate_album_id: '', sort: 'time_desc', target_user_id: id }, '作品读取'));
  if (!tab) return { results: [], cursor: '', hasMore: false };
  const d = await call(path, {}, { comment_source: 1506, count: 18, cursor: next, extra_param: { is_video_tab_comment: '1' }, locate_post_id: '',
    profile_user_type: 0, sort: 'time_desc', sub_tab_type: tab[1], tab_type: tab[0], target_user_id: id }, '作品读取');
  const seen = new Set(), results = [];
  for (const row of d.data_list || []) {
    const v = row.video || {}, sid = text(v.video_id), title = text(v.common?.title);
    if (!sid || sid === '0' || !title || seen.has(sid)) continue;
    seen.add(sid);
    results.push({ series_id: sid, series_title: title, cover: catalogCover(v.common.cover || ''), episode_count: Number(v.expand?.episode_cnt) || 0,
      description: text(v.common.intro), plays: Number(v.stat?.play_cnt) || 0 });
  }
  const info = d.common_list_info || {}, after = text(info.cursor), more = !!info.has_more && !!after && after !== next;
  return { results, cursor: more ? JSON.stringify({ tab, next: after }) : '', hasMore: more };
}

module.exports = { IDS, ofSeries, parsePeople, peopleQuery, profile, parseProfile, works, worksTab };
