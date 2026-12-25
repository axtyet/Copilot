import test from 'node:test';
import assert from 'node:assert/strict';
import {filterNodes} from '../extension/node-picker.js';

const nodes=[
  {name:'raw-tokyo-01',label:'工作线路',country:'JP',city:'Tokyo',type:'trojan',source:'subscription:Airport A'},
  {name:'raw-la-01',label:'工作线路',country:'US',city:'Los Angeles',type:'vmess',source:'subscription:Airport B'},
  {name:'US-looking-name',label:'尚未探测',source:'profile'}
];
const names=options=>filterNodes(nodes,options).map(node=>node.name);

test('route search matches nickname, original name, localized country, city and subscription',()=>{
  assert.deepEqual(names({query:'工作线路 日本'}),['raw-tokyo-01']);
  assert.deepEqual(names({query:'raw-la'}),['raw-la-01']);
  assert.deepEqual(names({query:'Los Angeles airport b'}),['raw-la-01']);
  assert.deepEqual(names({query:'ＴＯＫＹＯ'}),['raw-tokyo-01']);
});
test('region filters use measured metadata and never infer from a node name',()=>{
  assert.deepEqual(names({country:'US'}),['raw-la-01']);
  assert.deepEqual(names({country:'unknown'}),['US-looking-name']);
  assert.deepEqual(names({country:'JP',source:'subscription:Airport B'}),[]);
});
test('favorites and recent filters retain exact identities even when nicknames match',()=>{
  assert.deepEqual(names({query:'工作线路'}),['raw-tokyo-01','raw-la-01']);
  assert.deepEqual(names({tab:'favorites',favorites:['raw-la-01']}),['raw-la-01']);
  assert.deepEqual(names({tab:'recent',recent:['raw-tokyo-01'],country:'US'}),[]);
});
test('empty and unmatched search return bounded existing node records only',()=>{
  assert.deepEqual(names({query:'  '}),nodes.map(node=>node.name));
  assert.deepEqual(names({query:'nonexistent'}),[]);
  assert.deepEqual(filterNodes([],{query:'US'}),[]);
});
