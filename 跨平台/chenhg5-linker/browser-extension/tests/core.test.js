import {test} from 'node:test';
import assert from 'node:assert/strict';
import {makeSite, siteUrl, parseTrace, assertBinding, assertProxy, assertExit, assertFresh, assertGuardSample} from '../extension/core.js';

test('launch targets reject executable schemes, credentials and cross-origin health checks', () => {
  for (const url of ['javascript:alert(1)','file:///tmp/a','data:text/html,test','https://user:pass@example.com']) assert.throws(() => siteUrl(url));
  assert.throws(() => makeSite({name:'test',url:'https://a.test',healthUrl:'https://other.test'}));
  assert.equal(makeSite({name:'test',url:'https://a.test',country:'tw'}).country, 'TW');
});
test('a matching label never substitutes for the exact bound node', () => {
  assert.throws(() => assertBinding({enabled:true,node:'US-1',proxy:{}},{node:'US-2'}));
  assert.throws(() => assertBinding({enabled:false,node:'US-1',proxy:{}},{node:'US-1'}));
  assertBinding({enabled:true,node:'US-1',proxy:{}},{node:'US-1'});
});
test('a working but overridden, bypassed or wrong-port proxy is rejected', () => {
  const proxy={host:'127.0.0.1',port:7900};
  const setting={levelOfControl:'controlled_by_this_extension',value:{mode:'fixed_servers',rules:{singleProxy:{...proxy,scheme:'http'},bypassList:['<-loopback>']}}};
  assertProxy(setting,proxy);
  assert.throws(()=>assertProxy({...setting,levelOfControl:'controlled_by_other_extensions'},proxy));
  assert.throws(()=>assertProxy(setting,{...proxy,port:10808}));
  assert.throws(()=>assertProxy({...setting,value:{...setting.value,rules:{...setting.value.rules,bypassList:['*.test']}}},proxy));
});
test('freshness and real browser exit must agree, even in the same country', () => {
  const expected={ip:'203.0.113.10',country:'US'};
  assertExit(expected,expected,'US');
  assert.throws(()=>assertExit(expected,{...expected,ip:'203.0.113.11'},'US'));
  assert.throws(()=>assertExit(expected,expected,'TW'));
  assertFresh({checkedAt:1000},1001);
  assert.throws(()=>assertFresh({checkedAt:1000},11001));
  assert.throws(()=>assertFresh({}));
  assert.deepEqual(parseTrace('ip=203.0.113.10\nloc=US\n'),expected);
  assert.throws(()=>parseTrace('<html>bad gateway</html>'));
});
test('ongoing guard rejects failed, slow and unstable samples', () => {
  const policy={maxMs:2500,maxJitter:1000};
  assertGuardSample({ok:true,ms:150},100,policy);
  assert.throws(()=>assertGuardSample({ok:false,ms:100},100,policy));
  assert.throws(()=>assertGuardSample({ok:true,ms:2600},2400,policy));
  assert.throws(()=>assertGuardSample({ok:true,ms:1500},100,policy));
  assert.throws(()=>assertGuardSample(undefined,100,policy));
});
