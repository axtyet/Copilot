import {HOST, TRACE_URL, assertBinding, assertExit, assertGuardSample} from './core.js';

const ALARM = 'linker-profile-guard';
const BLOCK_BASE = 700000;
const MAX_TABS = 32;
const BLOCK_TYPES = ['main_frame','sub_frame','stylesheet','script','image','font','object','xmlhttprequest','ping','csp_report','media','websocket','webtransport','webbundle','other'];

export class TabGuard {
  constructor(browser, deps) {
    this.chrome = browser; this.deps = deps; this.tabs = new Map();
    this.timer = null; this.port = null; this.checking = false; this.ruleCounter = BLOCK_BASE;
    this.writes = Promise.resolve(); this.lastCheck = 0;
    this.ready = this.recover();
    browser.tabs.onRemoved.addListener(id => {void this.drop(id);});
    browser.tabs.onCreated.addListener(tab => {if (tab.openerTabId != null) void this.inherit(tab.openerTabId, tab.id);});
    browser.webNavigation.onCreatedNavigationTarget.addListener(d => {void this.inherit(d.sourceTabId, d.tabId);});
    browser.tabs.onUpdated.addListener((id, change) => {
      const entry = this.tabs.get(id);
      if (entry && change.url) {entry.lastUrl = change.url; void this.persist();}
    });
    browser.proxy.settings.onChange.addListener(() => {void this.settingsChanged();});
    browser.privacy.network.webRTCIPHandlingPolicy.onChange.addListener(() => {void this.settingsChanged();});
    browser.privacy.network.networkPredictionEnabled.onChange.addListener(() => {void this.settingsChanged();});
    browser.proxy.onProxyError.addListener(() => {
      if (!this.tabs.size) return;
      // Non-fatal errors can belong to unrelated browser background requests.
      // Confirm the protected route instead of closing healthy tabs for those.
      void this.tick();
    });
    browser.webRequest.onErrorOccurred.addListener(d => {
      if (this.tabs.has(d.tabId) && !['net::ERR_ABORTED', 'net::ERR_BLOCKED_BY_CLIENT'].includes(d.error)) {
        void this.trip([d.tabId], `页面网络请求失败：${d.error}`);
      }
    }, {urls: ['<all_urls>']});
    browser.alarms.onAlarm.addListener(alarm => {if (alarm.name === ALARM) void this.tick();});
  }

  async recover() {
    const saved = (await this.chrome.storage.session.get('protectedTabs')).protectedTabs || [];
    for (const entry of saved) {
      try {
        await this.chrome.tabs.get(entry.tabId);
        this.tabs.set(entry.tabId, {...entry, closing: false}); this.ruleCounter = Math.max(this.ruleCounter, entry.ruleId);
      } catch {} // A normally closed tab must never be resurrected as a guard.
    }
    if (this.tabs.size) await this.trip([...this.tabs.keys()], '守护进程已重新启动，旧的检查结果失效，请重新检查打开');
    if (!this.tabs.size) await this.chrome.alarms.clear(ALARM);
    else await this.chrome.alarms.create(ALARM, {periodInMinutes: 0.5});
    const stale = (await this.chrome.declarativeNetRequest.getSessionRules()).filter(r => r.id >= BLOCK_BASE && ![...this.tabs.values()].some(e => e.ruleId === r.id));
    if (stale.length) await this.chrome.declarativeNetRequest.updateSessionRules({removeRuleIds: stale.map(r => r.id)});
  }

  persist() {
    this.writes = this.writes.catch(() => {}).then(() => this.chrome.storage.session.set({protectedTabs: [...this.tabs.values()]}));
    return this.writes;
  }

  async keepAlive() {
    if (this.port) return;
    const port = this.chrome.runtime.connectNative(HOST); this.port = port;
    await new Promise((resolve, reject) => {
      let ready = false;
      const timeout = setTimeout(() => {reject(new Error('持续守护组件未就绪')); port.disconnect();}, 4000);
      port.onMessage.addListener(reply => {
        if (!ready && reply?.ok && reply.data?.ready) {ready = true; clearTimeout(timeout); resolve();}
      });
      port.onDisconnect.addListener(() => {
        const error = this.chrome.runtime.lastError;
        clearTimeout(timeout);
        if (!ready) reject(new Error('持续守护组件连接中断'));
        if (this.port === port) {
          this.port = null;
          if (this.tabs.size) void this.trip([...this.tabs.keys()], '本机守护组件连接中断');
        }
        void error;
      });
      port.postMessage({op: 'ping'});
    });
  }

  async start() {
    await this.keepAlive();
    if (!this.timer) this.timer = setInterval(() => {void this.tick();}, 5000);
    await this.chrome.alarms.create(ALARM, {periodInMinutes: 0.5});
  }

  async arm(tabId, site, check, cfg) {
    await this.ready;
    if (this.tabs.has(tabId)) return;
    if (this.tabs.size >= MAX_TABS) throw new Error('每个 Profile 最多守护 32 个标签页');
    if (!this.tabs.has(tabId) && new Set([...this.tabs.values()].map(e => e.site.id).concat(site.id)).size > 8) throw new Error('每个 Profile 最多同时守护 8 个网站');
    await this.keepAlive();
    this.tabs.set(tabId, {tabId, ruleId: ++this.ruleCounter, site: structuredClone(site), exit: {...check.exit}, lastMs: check.avgMs,
      identity: cfg.identity, node: cfg.node, proxy: {...cfg.proxy}, policy: {...cfg.policy}, lastUrl: site.url, familyId: check.familyId ?? tabId, closing: false});
    await this.persist(); await this.start(); await this.badge();
  }

  async inherit(parentId, tabId) {
    await this.ready;
    const parent = this.tabs.get(parentId);
    if (!parent || this.tabs.has(tabId)) return;
    try {
      if (parent.closing) {await this.chrome.tabs.remove(tabId); return;}
      const cfg = await this.deps.config();
      await this.arm(tabId, parent.site, {exit: parent.exit, avgMs: parent.lastMs, familyId: parent.familyId}, cfg);
    } catch {try {await this.chrome.tabs.remove(tabId);} catch {}}
  }

  async drop(id) {
    const entry = this.tabs.get(id);
    if (!entry) return;
    this.tabs.delete(id);
    await this.persist();
    await this.chrome.declarativeNetRequest.updateSessionRules({removeRuleIds: [entry.ruleId]}).catch(() => {});
    if (!this.tabs.size) {
      clearInterval(this.timer); this.timer = null;
      const port = this.port; this.port = null; if (port) port.disconnect();
      await this.chrome.alarms.clear(ALARM);
    }
    await this.badge();
  }

  async badge() {
    if (this.tabs.size) {await this.chrome.action.setBadgeText({text: `G${this.tabs.size}`});await this.chrome.action.setBadgeBackgroundColor({color: '#3d7964'});}
    else {const cfg = await this.deps.config();await this.chrome.action.setBadgeText({text: cfg.enabled ? 'ON' : ''});}
  }

  async trip(ids, reason) {
    const families = new Set(ids.map(id=>this.tabs.get(id)?.familyId).filter(id=>id!=null));
    const entries = [...this.tabs.values()].filter(e => (ids.includes(e.tabId) || families.has(e.familyId)) && !e.closing);
    if (!entries.length) return;
    for (const entry of entries) entry.closing = true;
    // Install tab-scoped blocks before asking Chrome to close pages. Existing
    // WebSocket messages are not filtered by DNR; closing the tab ends them.
    let blocked = true;
    try {
      await this.chrome.declarativeNetRequest.updateSessionRules({removeRuleIds: entries.map(e => e.ruleId), addRules: entries.map(e => ({id: e.ruleId, priority: 10000, action: {type: 'block'}, condition: {tabIds: [e.tabId], urlFilter: '*', resourceTypes: BLOCK_TYPES}}))});
    } catch {blocked = false;}
    await this.persist();
    const names = [...new Set(entries.map(e => e.site.name))];
    let closed = 0;
    for (const entry of entries) {
      try {await this.chrome.tabs.remove(entry.tabId); closed++; await this.drop(entry.tabId);} catch {
        try {await this.chrome.tabs.get(entry.tabId);} catch {await this.drop(entry.tabId);}
      }
    }
    await this.chrome.storage.local.set({guardIncident: {time: Date.now(), reason, names, closed, requested: entries.length, blocked}});
    await this.chrome.action.setBadgeText({text: '!'});await this.chrome.action.setBadgeBackgroundColor({color: '#a24c4c'});
  }

  async closeAll(reason) {await this.ready; await this.trip([...this.tabs.keys()], reason);}

  async settingsChanged() {
    await this.ready;
    if (!this.tabs.size) return;
    try {await this.deps.verifyBrowser(await this.deps.config());}
    catch (error) {await this.trip([...this.tabs.keys()], error.message);}
  }

  async tick() {
    await this.ready;
    if (this.checking || !this.tabs.size) return;
    this.checking = true;
    const observedIds = [...this.tabs.keys()];
    try {
      const cfg = await this.deps.config();
      const entries = [...this.tabs.values()].filter(e => !e.closing);
      const quarantined = [...this.tabs.values()].filter(e => e.closing);
      for (const entry of quarantined) {try {await this.chrome.tabs.remove(entry.tabId);await this.drop(entry.tabId);} catch {}}
      if (!entries.length) return;
      for (const entry of entries) {
        assertBinding(cfg, entry.site);
        if (cfg.identity !== entry.identity || JSON.stringify(cfg.proxy) !== JSON.stringify(entry.proxy)) throw new Error('Profile 代理身份或入口发生变化');
      }
      await this.deps.verifyBrowser(cfg);
      const targets = [...new Map(entries.map(e => [e.site.id, {key: e.site.id, url: e.site.url, healthUrl: e.site.healthUrl}])).values()];
      const result = await this.deps.native({op: 'watch', identity: cfg.identity, node: cfg.node, proxy: cfg.proxy, url: TRACE_URL, targets, policy: cfg.policy}, 15000);
      const observed = await this.deps.fetchExit(3500);
      assertExit(result.exit, observed);
      await this.deps.verifyBrowser(await this.deps.config());
      for (const entry of entries) {
        if (!this.tabs.has(entry.tabId) || entry.closing) continue;
        try {
          assertExit(entry.exit, observed, entry.site.country);
          const sample = result.targets.find(t => t.key === entry.site.id);
          assertGuardSample(sample, entry.lastMs, entry.policy);
          entry.lastMs = sample.ms;
        } catch (error) {await this.trip([entry.tabId], error.message);}
      }
      this.lastCheck = Date.now(); await this.persist();
    } catch (error) {await this.trip(observedIds, `持续守护：${error.message}`);}
    finally {this.checking = false;}
  }

  async state() {
    await this.ready;
    return {count: this.tabs.size, lastCheck: this.lastCheck, incident: (await this.chrome.storage.local.get('guardIncident')).guardIncident};
  }
}
