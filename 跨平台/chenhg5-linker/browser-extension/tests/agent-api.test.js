import test from 'node:test';
import assert from 'node:assert/strict';
import {createAgentAPI} from '../extension/agent-api.js';

function fixture(){
  const writes=[];
  const current={config:{identity:'never-expose-proxy-credential',label:'Work',node:'US',enabled:true,guardEnabled:true,generation:8,policy:{samples:3,timeout:6,maxMs:2500,maxJitter:1000},sites:[{id:'one',name:'Example',url:'https://example.test/',healthUrl:'https://example.test/',node:'US',country:'US'}]},snapshot:{running:true,mode:'rule',nodes:[{name:'US',label:'USA',country:'US'}]},proxyControl:'controlled_by_this_extension',guard:{count:2}};
  const api=createAgentAPI({state:async()=>structuredClone(current),profile:async()=>'p_'+'a'.repeat(32),dispatch:async command=>{writes.push(command);current.config.generation++;return {message:'applied'};}});
  return {api,writes,current};
}
const call=(method,params={},extra={})=>({version:1,method,params,...extra});

test('Agent reads expose public state without the proxy authentication identity',async()=>{
  const {api}=fixture();
  const result=await api(call('profile.get'));
  assert.equal(result.ok,true);assert.equal(result.data.profile.label,'Work');assert.equal(result.data.profile.generation,8);
  assert.ok(!JSON.stringify(result).includes('never-expose'));
  assert.equal((await api(call('nodes.list'))).data.nodes[0].name,'US');
  assert.equal((await api(call('sites.list'))).data.sites[0].id,'one');
});
test('Agent mutations default to a dry run and describe protected-tab impact',async()=>{
  const {api,writes}=fixture();
  const result=await api(call('profile.activate',{node:'US'}));
  assert.equal(result.data.applied,false);assert.equal(result.data.plan.generation,8);assert.equal(result.data.plan.protectedTabs,2);assert.equal(result.data.plan.mayCloseProtectedTabs,true);
  assert.deepEqual(writes,[]);
});
test('explicit apply dispatches the existing action and preserves an omitted profile label',async()=>{
  const {api,writes}=fixture();
  const result=await api(call('profile.activate',{node:'US'},{apply:true,ifGeneration:8}));
  assert.equal(result.data.applied,true);assert.equal(result.data.generation,9);
  assert.equal(writes.length,1);assert.equal(typeof writes[0].isAgentAuthorized,'function');
  const {isAgentAuthorized,...command}=writes[0];assert.equal(isAgentAuthorized(),true);
  assert.deepEqual(command,{op:'activate',node:'US',label:'Work',expectedGeneration:8});
});
test('stale plans and invalid node identities never reach mutations',async()=>{
  const {api,writes}=fixture();
  assert.equal((await api(call('profile.activate',{node:'US'},{apply:true,ifGeneration:7}))).error.code,'STALE_PLAN');
  assert.equal((await api(call('profile.activate',{node:'USA'},{apply:true}))).error.code,'INVALID_NODE');
  assert.equal((await api(call('guard.set',{enabled:true},{ifGeneration:-1}))).error.code,'INVALID_ARGUMENT');
  assert.deepEqual(writes,[]);
});
test('Agent API rejects executable operations, injected fields and unknown website IDs',async()=>{
  const {api,writes}=fixture();
  for(const request of [call('eval',{script:'anything'}),call('profile.activate',{node:'US',identity:'override'}),call('sites.upsert',{site:{name:'A',url:'javascript:alert(1)'}}),call('sites.upsert',{site:{id:'missing',name:'A',url:'https://a.test'}}),call('sites.remove',{id:'missing'}),call('site.launch',{id:'missing'}),call('guard.set',{enabled:'yes'}),call('nodes.list',{unexpected:1}),call('profile.restore',{}, {apply:'yes'})]){
    assert.equal((await api(request)).ok,false,JSON.stringify(request));
  }
  assert.deepEqual(writes,[]);
});
test('website and policy actions retain URL, node and threshold validation',async()=>{
  const {api,writes}=fixture();
  assert.equal((await api(call('sites.upsert',{site:{name:'A',url:'https://a.test',healthUrl:'https://b.test',node:'US'}}))).ok,false);
  assert.equal((await api(call('policy.set',{policy:{samples:1,timeout:6,maxMs:2500,maxJitter:1000}}))).ok,false);
  const result=await api(call('site.launch',{id:'one'}));assert.equal(result.data.applied,false);assert.equal(result.data.plan.opensWebsite,true);
  assert.deepEqual(writes,[]);
});
test('a channel revoked while reading state cannot execute a pending mutation',async()=>{
  let allowed=true;let writes=0;
  const base=fixture();
  const api=createAgentAPI({state:async()=>{allowed=false;return base.current;},profile:async()=>'p_'+'a'.repeat(32),dispatch:async()=>{writes++;}});
  const result=await api(call('profile.restore',{}, {apply:true}),()=>allowed);
  assert.equal(result.error.code,'ACCESS_DISABLED');assert.equal(writes,0);
});
