const $ = id => document.getElementById(id);
const displayNames = new Intl.DisplayNames(['zh-CN'], {type:'region'});
const englishNames = new Intl.DisplayNames(['en'], {type:'region'});
export const countryName = code => code ? displayNames.of(code) || code : '地区未知';
export const sourceName = source => source?.startsWith('subscription:') ? source.slice(13) : source === 'profile' || !source ? '手动导入' : source;
const normalize = value => String(value || '').normalize('NFKC').toLocaleLowerCase();

export function filterNodes(nodes, {query='', country='', source='', tab='all', favorites=[], recent=[]}={}) {
  const terms=normalize(query).trim().split(/\s+/).filter(Boolean);
  return nodes.filter(node=>{
    if(country && (node.country || 'unknown')!==country) return false;
    if(source && (node.source || 'profile')!==source) return false;
    if(tab==='favorites' && !favorites.includes(node.name)) return false;
    if(tab==='recent' && !recent.includes(node.name)) return false;
    const text=normalize([node.label,node.name,node.type,node.city,node.country,countryName(node.country),node.country ? englishNames.of(node.country) : '',sourceName(node.source)].join(' '));
    return terms.every(term=>text.includes(term));
  });
}

export class NodePicker {
  constructor(nodes) {
    this.nodes=nodes;this.prefs={favorites:[],recent:[]};this.tab='all';
    $('nodeSearch').addEventListener('input',()=>this.render());
    for(const id of ['nodeCountry','nodeSource']) $(id).addEventListener('change',()=>this.render());
    for(const button of document.querySelectorAll('[data-node-tab]')) button.addEventListener('click',()=>{this.tab=button.dataset.nodeTab;this.render();});
    $('cancelNode').addEventListener('click',()=>$('nodeDialog').close());
    $('nodeDialog').addEventListener('keydown',event=>{
      if(event.key==='Escape'){event.preventDefault();event.stopPropagation();$('nodeDialog').close();}
    });
    $('nodeSearch').addEventListener('keydown',event=>{
      if(event.key==='ArrowDown'){event.preventDefault();$('nodeList').querySelector('.node-choice')?.focus();}
      if(event.key==='Enter'){event.preventDefault();$('nodeList').querySelector('.node-choice')?.click();}
    });
    $('nodeList').addEventListener('keydown',event=>{
      if(!['ArrowDown','ArrowUp','Home','End'].includes(event.key) || !event.target.classList.contains('node-choice'))return;
      event.preventDefault();const choices=[...$('nodeList').querySelectorAll('.node-choice')];let index=choices.indexOf(event.target);
      index=event.key==='Home' ? 0 : event.key==='End' ? choices.length-1 : Math.max(0,Math.min(choices.length-1,index+(event.key==='ArrowDown' ? 1 : -1)));choices[index]?.focus();
    });
  }

  async open(value, select) {
    if($('nodeDialog').open)return;
    this.value=value;this.select=select;this.tab='all';
    const saved=(await chrome.storage.local.get('nodePicker')).nodePicker || {};
    for(const key of ['favorites','recent'])this.prefs[key]=Array.isArray(saved[key]) ? [...new Set(saved[key].filter(v=>typeof v==='string'))].slice(0,128) : [];
    $('nodeSearch').value='';
    const nodes=this.nodes();
    $('nodeCountry').replaceChildren(new Option('全部地区',''));
    const countries=[...new Set(nodes.map(node=>node.country || 'unknown'))].sort((a,b)=>countryName(a==='unknown' ? '' : a).localeCompare(countryName(b==='unknown' ? '' : b),'zh-CN'));
    for(const country of countries)$('nodeCountry').add(new Option(countryName(country==='unknown' ? '' : country),country));
    $('nodeSource').replaceChildren(new Option('全部订阅 / 来源',''));
    const sources=[...new Set(nodes.map(node=>node.source || 'profile'))];
    for(const source of sources)$('nodeSource').add(new Option(sourceName(source),source));
    this.render();$('nodeDialog').showModal();$('nodeSearch').focus();
  }

  async store() {await chrome.storage.local.set({nodePicker:this.prefs});}

  render() {
    const nodes=this.nodes();const matches=filterNodes(nodes,{query:$('nodeSearch').value,country:$('nodeCountry').value,source:$('nodeSource').value,tab:this.tab,...this.prefs});
    for(const button of document.querySelectorAll('[data-node-tab]')){const active=button.dataset.nodeTab===this.tab;button.classList.toggle('is-active',active);button.setAttribute('aria-pressed',String(active));}
    $('nodeResultCount').textContent=`${matches.length} / ${nodes.length} 条线路`;
    $('nodeList').replaceChildren();
    const used=new Set();
    const section=(title,items)=>{
      items=items.filter(node=>!used.has(node.name));if(!items.length)return;
      const heading=document.createElement('h3');heading.textContent=title;$('nodeList').append(heading);
      for(const node of items){used.add(node.name);this.row(node);}
    };
    if(this.tab==='all' && !$('nodeSearch').value.trim()){
      section('当前所选',matches.filter(node=>node.name===this.value));
      section('收藏',matches.filter(node=>this.prefs.favorites.includes(node.name)));
      section('最近选择',this.prefs.recent.map(name=>matches.find(node=>node.name===name)).filter(Boolean));
    }
    if(this.tab==='recent')section('最近选择',this.prefs.recent.map(name=>matches.find(node=>node.name===name)).filter(Boolean));
    for(const source of [...new Set(matches.map(node=>node.source || 'profile'))])section(sourceName(source),matches.filter(node=>(node.source || 'profile')===source));
    if(!matches.length){const empty=document.createElement('p');empty.className='node-empty';empty.textContent=this.tab==='favorites' ? '还没有匹配的收藏。点线路右侧的星标即可收藏。' : this.tab==='recent' ? '还没有匹配的最近选择。选过的线路会出现在这里。' : '没有匹配的线路，试试其他关键词或清除筛选。';$('nodeList').append(empty);}
  }

  row(node) {
    const row=document.createElement('div');row.className='node-row'+(node.name===this.value ? ' is-selected' : '');
    const choose=document.createElement('button');choose.type='button';choose.className='node-choice';choose.dataset.node=node.name;
    choose.setAttribute('aria-label',`选择线路 ${node.label || node.name}`);
    const marker=document.createElement('span');marker.className='node-marker';marker.textContent=node.name===this.value ? '✓' : '';marker.setAttribute('aria-hidden','true');
    const copy=document.createElement('span');copy.className='node-copy';
    const title=document.createElement('strong');title.textContent=node.label || node.name;copy.append(title);
    if(node.label && node.label!==node.name){const original=document.createElement('span');original.className='node-original';original.textContent=node.name;copy.append(original);}
    const details=document.createElement('span');details.className='node-meta';details.textContent=[countryName(node.country),node.city,node.type?.toUpperCase(),sourceName(node.source)].filter(Boolean).join(' · ');copy.append(details);
    const age=node.regionCheckedAt ? Date.now()-Date.parse(node.regionCheckedAt) : Infinity;
    details.title=node.country ? `Linker 上次出口探测记录${Number.isFinite(age) && age<=86400000 && age>=0 ? '' : '（可能过期）'}${node.regionError ? '；最近一次探测有错误' : ''}。仅供筛选，启动仍须实时检查。` : '没有出口探测记录；不从名称推断地区。';
    choose.append(marker,copy);
    choose.addEventListener('click',async()=>{
      this.prefs.recent=[node.name,...this.prefs.recent.filter(name=>name!==node.name)].slice(0,8);
      try{await this.store();}catch{} // UI preferences must not prevent a valid selection.
      this.select(node.name);$('nodeDialog').close();
    });
    const star=document.createElement('button');star.type='button';star.className='node-star';const favorite=this.prefs.favorites.includes(node.name);
    star.textContent=favorite ? '★' : '☆';star.setAttribute('aria-label',`${favorite ? '取消收藏' : '收藏'} ${node.label || node.name}`);star.setAttribute('aria-pressed',String(favorite));
    star.addEventListener('click',async()=>{
      if(favorite)this.prefs.favorites=this.prefs.favorites.filter(name=>name!==node.name);
      else this.prefs.favorites=[node.name,...this.prefs.favorites].slice(0,128);
      try{await this.store();}catch{}
      const search=$('nodeSearch').value;this.render();const replacement=[...$('nodeList').querySelectorAll('.node-choice')].find(button=>button.dataset.node===node.name);
      (replacement?.nextElementSibling || $('nodeSearch')).focus();$('nodeSearch').value=search;
    });
    row.append(choose,star);$('nodeList').append(row);
  }
}
