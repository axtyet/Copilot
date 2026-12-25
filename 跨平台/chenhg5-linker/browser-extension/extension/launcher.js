import {NodePicker, countryName} from './node-picker.js';
const $ = id => document.getElementById(id);
let state;
let working = false;
let view = 'sites';

async function request(op, payload = {}) {
  const result = await chrome.runtime.sendMessage({op, ...payload});
  if (!result?.ok) throw new Error(result?.error || '扩展连接失败，请重新打开启动器');
  return result.data;
}

function icon(name, small = false) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  svg.classList.add('icon'); if (small) svg.classList.add('small');
  svg.setAttribute('aria-hidden', 'true');
  const use = document.createElementNS('http://www.w3.org/2000/svg', 'use');
  use.setAttribute('href', `#i-${name}`); svg.append(use); return svg;
}

function notice(text, bad = false) {
  $('notice').hidden = false; $('noticeText').textContent = text;
  $('notice').classList.toggle('failure', bad);
}

const picker=new NodePicker(()=>state?.snapshot?.nodes || []);
function nodeOptions(input,value='') {
  input.value=value;
  const node=state.snapshot?.nodes.find(node=>node.name===value);
  const button=$(input.id+'Button');const text=button.querySelector('span');
  text.textContent=value ? node ? node.label : value+'（不可用）' : '选择线路…';
  text.title=node ? [node.name,countryName(node.country),node.city].filter(Boolean).join(' · ') : text.textContent;
}
for(const id of ['routeNode','siteNode']) $(id+'Button').addEventListener('click',()=>picker.open($(id).value,value=>nodeOptions($(id),value)));

function label(node) { return state.snapshot?.nodes.find(n => n.name === node)?.label || node; }

function showView(next, focus = false) {
  view = next;
  $('sitesView').hidden = next !== 'sites'; $('settingsView').hidden = next !== 'settings';
  $('sitesTools').hidden = next !== 'sites';
  $('viewTitle').textContent = next === 'sites' ? '网站' : '设置';
  $('viewDescription').textContent = next === 'sites' ? '检查线路，然后安心打开。' : '为当前 Profile 设置线路和检查标准。';
  for (const [id, selected] of [['navSites',next==='sites'],['navSettings',next==='settings']]) {
    $(id).classList.toggle('is-active', selected);
    if (selected) $(id).setAttribute('aria-current','page'); else $(id).removeAttribute('aria-current');
  }
  if (focus) $('viewTitle').focus({preventScroll:true});
}

function siteDialog(site) {
  document.querySelectorAll('.site-menu[open]').forEach(menu => menu.open = false);
  $('siteForm').reset(); $('formError').textContent = '';
  $('dialogTitle').textContent = site ? '编辑网站' : '添加网站';
  $('siteId').value = site?.id || ''; $('siteName').value = site?.name || '';
  $('siteUrl').value = site?.url || ''; $('healthUrl').value = site?.healthUrl || '';
  $('siteCountry').value = site?.country || '';
  $('siteForm').querySelector('details').open = Boolean(site && site.healthUrl !== site.url);
  nodeOptions($('siteNode'), site?.node || state.config.node);
  $('siteDialog').showModal();
}

function siteIcon(site) {
  const host = new URL(site.url).hostname;
  const wrapper = document.createElement('div'); wrapper.className = 'site-icon';
  let symbol = 'globe';
  if (host === 'chatgpt.com' || host.endsWith('.chatgpt.com')) {wrapper.classList.add('chat');symbol='chat';}
  else if (host === 'claude.ai' || host.endsWith('.claude.ai')) {wrapper.classList.add('claude');symbol='spark';}
  else if (host === 'gemini.google.com') {wrapper.classList.add('gemini');symbol='star';}
  wrapper.append(icon(symbol)); return wrapper;
}

function renderSites() {
  const cfg = state.config;
  const query = $('siteSearch').value.trim().toLocaleLowerCase();
  const sites = cfg.sites.filter(site => `${site.name} ${site.url}`.toLocaleLowerCase().includes(query));
  $('siteCount').textContent = cfg.sites.length;
  $('sites').replaceChildren();
  for (const site of sites) {
    const card = document.createElement('article'); card.className = 'site-card';
    const top = document.createElement('div'); top.className = 'card-top';
    const menu = document.createElement('details'); menu.className = 'site-menu';
    const more = document.createElement('summary'); more.textContent = '…'; more.setAttribute('aria-label',`${site.name} 的更多操作`);
    const items = document.createElement('div'); items.className = 'menu-items';
    const edit = document.createElement('button'); edit.className = 'edit'; edit.textContent = '编辑网站'; edit.disabled = working;
    edit.addEventListener('click', () => siteDialog(site));
    const remove = document.createElement('button'); remove.className = 'delete'; remove.textContent = '移除网站'; remove.disabled = working;
    remove.addEventListener('click', () => perform(async () => {await request('removeSite',{id:site.id});}));
    items.append(edit,remove);menu.append(more,items);top.append(siteIcon(site),menu);
    const title = document.createElement('h3'); title.textContent = site.name;
    const domain = document.createElement('p'); domain.className = 'site-domain'; domain.textContent = new URL(site.url).host;
    const binding = document.createElement('div'); binding.className = 'binding' + (site.node && cfg.node !== site.node ? ' mismatch' : '');
    const route = document.createElement('span');route.className='binding-label';route.textContent=site.node ? label(site.node) : '尚未绑定线路';
    binding.title = `${route.textContent}${site.node && cfg.node !== site.node ? ' · 当前线路不符' : ''}${site.country ? ` · 要求 ${site.country} 出口` : ''}`;
    binding.append(icon('link',true),route);
    if(site.node && cfg.node !== site.node){const mismatch=document.createElement('span');mismatch.className='binding-state';mismatch.textContent='线路不符';binding.append(mismatch);}
    if (site.country) {const country=document.createElement('span');country.className='country-label';country.textContent=site.country;country.setAttribute('aria-label',`要求 ${site.country} 出口`);binding.append(country);}
    const start = document.createElement('button');start.className='launch';start.disabled=working;
    const startLabel=document.createElement('span');startLabel.textContent='检查并打开';start.append(startLabel,icon('arrow',true));
    start.setAttribute('aria-label',`检查并打开 ${site.name}`);
    start.addEventListener('click', () => perform(async () => {
      startLabel.textContent = '正在检查…';start.setAttribute('aria-busy','true');
      notice(`正在检查 ${site.name} 的线路、${cfg.policy.samples} 次连接和实际出口…`);
      const result = await request('launch',{id:site.id});
      notice(`${site.name} 已打开 · ${result.exit.country} ${result.exit.ip} · 平均 ${result.avgMs} ms · 波动 ${result.jitterMs} ms`);
    }));
    card.append(top,title,domain,binding,start);$('sites').append(card);
  }
  if (!sites.length) {
    const empty=document.createElement('div');empty.className='empty-state';empty.setAttribute('role','status');
    const title=document.createElement('strong');title.textContent=query ? '没有匹配的网站' : '添加你的第一个网站';
    const hint=document.createElement('span');hint.textContent=query ? '试试其他关键词。' : '为网站绑定一条线路，然后从这里打开。';
    empty.append(icon(query ? 'search' : 'globe'),title,hint);$('sites').append(empty);
  }
}

function renderGuard() {
  const g=state.guard || {};
  $('guardEnabled').checked=state.config.guardEnabled;
  document.querySelector('.guard-panel').classList.toggle('is-off',!state.config.guardEnabled);
  $('guardCount').textContent=`${g.count || 0} 个标签页`;
  $('guardStatus').textContent=state.config.guardEnabled
    ? `${g.count ? '正在守护已打开的页面。' : '异常时阻断新请求，并关闭受保护页面。'}${g.lastCheck ? ` 最近复核 ${new Date(g.lastCheck).toLocaleTimeString([], {hour:'2-digit',minute:'2-digit'})}` : ''}`
    : '仅做启动前检查，打开后不会自动关页。';
  $('guardIncident').hidden=!g.incident;
  if(g.incident) $('guardIncident').textContent=`${g.incident.names.join('、')}：${g.incident.reason}。已关闭 ${g.incident.closed}/${g.incident.requested} 个标签页${g.incident.blocked ? '' : '（阻断规则未能安装，已直接请求关页）'}`;
}

function renderAgent() {
  const agent=state.agent || {};
  $('agentEnabled').checked=Boolean(agent.enabled);
  $('agentStatus').textContent=agent.status==='connected' ? '已连接 · 本机 Agent 可操作当前 Profile' : agent.status==='connecting' ? '正在连接本机 Agent 组件…' : agent.enabled ? agent.error || 'Agent 组件未连接，请检查本机组件安装' : '接口已关闭';
  $('agentProfile').textContent=agent.id ? `当前 Profile ID：${agent.id}` : '';
}

function render() {
  const cfg=state.config;
  $('profileTitle').textContent=cfg.label || '当前 Profile';
  $('profileRoute').textContent=cfg.node ? label(cfg.node) : '尚未选择线路';$('profileRoute').title=$('profileRoute').textContent;
  $('profileLabel').value=cfg.label;
  const active=cfg.enabled && state.snapshot?.running && !state.error;
  $('status').textContent=active ? '线路已启用' : state.error ? '检查未就绪' : cfg.enabled ? 'Linker 未运行' : '尚未启用线路';
  $('status').className=active ? 'connection-status on' : 'connection-status';
  nodeOptions($('routeNode'),cfg.node);
  for(const key of ['samples','timeout','maxMs','maxJitter']) $(key).value=cfg.policy[key];
  renderGuard();renderAgent();renderSites();showView(view);
  if(state.error) notice(state.error,true);
}

async function refresh() {state=await request('state');render();}
async function perform(fn) {
  if(working) return;
  working=true;document.body.classList.add('is-working');
  document.querySelectorAll('button').forEach(button=>button.disabled=true);
  try {await fn();}catch(error){notice(error.message,true);}
  finally {
    try {await refresh();}catch(error){notice(error.message,true);}
    working=false;document.body.classList.remove('is-working');document.querySelectorAll('button').forEach(button=>button.disabled=false);
  }
}

$('navSites').addEventListener('click',()=>showView('sites',true));
$('navSettings').addEventListener('click',()=>showView('settings',true));
$('openProfile').addEventListener('click',()=>showView('settings',true));
$('siteSearch').addEventListener('input',()=>{if(state)renderSites();});
$('dismissNotice').addEventListener('click',()=>{$('notice').hidden=true;});
for(const id of ['openHelp','scopeHelp']) $(id).addEventListener('click',()=>$('helpDialog').showModal());
$('closeHelp').addEventListener('click',()=>$('helpDialog').close());
$('routeForm').addEventListener('submit',event=>{
  event.preventDefault();if(!$('routeNode').value){notice('请先选择一条具体线路',true);$('routeNodeButton').focus();return;}perform(async()=>{const result=await request('activate',{node:$('routeNode').value,label:$('profileLabel').value});notice(result.message);showView('sites');});
});
$('deactivate').addEventListener('click',()=>perform(async()=>{notice((await request('deactivate')).message);}));
$('agentEnabled').addEventListener('change',()=>perform(async()=>{notice((await request('setAgentAccess',{enabled:$('agentEnabled').checked})).message);}));
$('guardEnabled').addEventListener('change',()=>perform(async()=>{notice((await request('setGuard',{enabled:$('guardEnabled').checked})).message);}));
$('addSite').addEventListener('click',()=>siteDialog());
$('cancelSite').addEventListener('click',()=>$('siteDialog').close());
$('siteForm').addEventListener('submit',async event=>{
  event.preventDefault();if(working)return;
  if(!$('siteNode').value){$('formError').textContent='请先选择网站绑定的线路';$('siteNodeButton').focus();return;}
  const site={id:$('siteId').value,name:$('siteName').value,url:$('siteUrl').value,healthUrl:$('healthUrl').value,node:$('siteNode').value,country:$('siteCountry').value};
  try {await request('saveSite',{site});$('siteDialog').close();notice('网站已保存');await refresh();}
  catch(error){$('formError').textContent=error.message;}
});
$('policyForm').addEventListener('submit',event=>{
  event.preventDefault();perform(async()=>{const policy=Object.fromEntries(['samples','timeout','maxMs','maxJitter'].map(key=>[key,Number($(key).value)]));notice((await request('savePolicy',{policy})).message);});
});
document.addEventListener('pointerdown',event=>{document.querySelectorAll('.site-menu[open]').forEach(menu=>{if(!menu.contains(event.target))menu.open=false;});});
document.addEventListener('keydown',event=>{
  if(event.key==='Escape') document.querySelectorAll('.site-menu[open]').forEach(menu=>menu.open=false);
  if(event.key==='/' && view==='sites' && !event.ctrlKey && !event.metaKey && !event.altKey && !['INPUT','TEXTAREA','SELECT'].includes(event.target.tagName) && !document.querySelector('dialog[open]')){event.preventDefault();$('siteSearch').focus();}
});
refresh().catch(error=>notice(error.message,true));
setInterval(async()=>{if(working || document.hidden || !state)return;try{const latest=await request('state');state.guard=latest.guard;state.agent=latest.agent;renderGuard();renderAgent();}catch{}},5000);
