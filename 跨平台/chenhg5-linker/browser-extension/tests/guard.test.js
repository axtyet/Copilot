import {test} from 'node:test';
import assert from 'node:assert/strict';
import {TabGuard} from '../extension/guard.js';

function recoveryFixture(failClose = false) {
  const event = () => ({addListener() {}});
  const calls = [];
  const protectedTab = {tabId:201,ruleId:700001,closing:true,familyId:201,site:{id:'one',name:'protected'}};
  const session = {protectedTabs:[protectedTab]};
  const local = {};
  const tabs = new Set([201,301]); // 301 is an unrelated manual tab.
  let rules = [];
  const browser = {
    storage:{session:{get:async()=>structuredClone(session),set:async data=>Object.assign(session,structuredClone(data))},local:{get:async()=>local,set:async data=>Object.assign(local,data)}},
    tabs:{onRemoved:event(),onCreated:event(),onUpdated:event(),get:async id=>{if(!tabs.has(id))throw Error('missing');return{id};},remove:async id=>{calls.push(['close',id]);if(failClose)throw Error('close failed');tabs.delete(id);}},
    declarativeNetRequest:{getSessionRules:async()=>rules,updateSessionRules:async update=>{if(update.addRules?.length)calls.push(['block',update.addRules[0].condition.tabIds[0]]);rules=rules.filter(r=>!update.removeRuleIds?.includes(r.id));rules.push(...(update.addRules||[]));}},
    alarms:{onAlarm:event(),clear:async()=>{calls.push(['clear-alarm']);},create:async()=>{calls.push(['retry-alarm']);}},
    action:{setBadgeText:async()=>{},setBadgeBackgroundColor:async()=>{}},
    proxy:{settings:{onChange:event()},onProxyError:event()},
    privacy:{network:{webRTCIPHandlingPolicy:{onChange:event()},networkPredictionEnabled:{onChange:event()}}},
    webRequest:{onErrorOccurred:event()},webNavigation:{onCreatedNavigationTarget:event()},
  };
  const deps={config:async()=>({enabled:true}),native:async()=>{throw Error('must not trust or probe stale guards');}};
  return {browser,deps,calls,tabs,session,local,getRules:()=>rules,allowClose:()=>{failClose=false;}};
}

test('worker recovery quarantines and closes an interrupted closure, without closing manual tabs',async()=>{
  const fixture=recoveryFixture();const guard=new TabGuard(fixture.browser,fixture.deps);await guard.ready;
  assert.ok(fixture.calls.findIndex(c=>c[0]==='block') < fixture.calls.findIndex(c=>c[0]==='close'));
  assert.equal(fixture.tabs.has(201),false);assert.equal(fixture.tabs.has(301),true);assert.equal(guard.tabs.size,0);
  assert.equal(fixture.local.guardIncident.closed,1);
});

test('a failed close retains network quarantine and arranges a retry after worker recovery',async()=>{
  const fixture=recoveryFixture(true);const guard=new TabGuard(fixture.browser,fixture.deps);await guard.ready;
  assert.equal(guard.tabs.size,1);assert.equal(fixture.getRules().length,1);
  assert.ok(fixture.calls.some(c=>c[0]==='retry-alarm'));
  fixture.allowClose();await guard.tick();
  assert.equal(fixture.tabs.has(201),false);assert.equal(fixture.tabs.has(301),true);
  assert.equal(guard.tabs.size,0);assert.equal(fixture.getRules().length,0);
});
