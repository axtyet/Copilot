// Local fixtures only: no real nodes, user browser profile, or system proxy.
const fs=require('node:fs');
const path=require('node:path');
const os=require('node:os');
const http=require('node:http');
const https=require('node:https');
const net=require('node:net');
const crypto=require('node:crypto');
const assert=require('node:assert/strict');
const {execFileSync,execFile}=require('node:child_process');
const {promisify}=require('node:util');
const {chromium}=require(process.env.PLAYWRIGHT_MODULE || 'playwright-core');

(async()=>{
  const root=fs.mkdtempSync(path.join(os.tmpdir(),'linker-launcher-e2e-'));
  const agentRun=fs.mkdtempSync(path.join('/tmp','ll-e2e-agent-'));
  const extension=path.resolve(__dirname,'../extension');
  const manifest=JSON.parse(fs.readFileSync(path.join(extension,'manifest.json')));
  const id=[...crypto.createHash('sha256').update(Buffer.from(manifest.key,'base64')).digest('hex').slice(0,32)].map(c=>String.fromCharCode(97+parseInt(c,16))).join('');
  const origin=`chrome-extension://${id}/`;
  const fixturePath=path.join(root,'state.json');
  fs.writeFileSync(path.join(root,'regions.json'),JSON.stringify({US:{country:'US',city:'Los Angeles',checked_at:new Date().toISOString()},TW:{country:'TW',city:'Taipei',checked_at:new Date().toISOString()}}));
  let fixture={revision:1,rules:[],port:0,mode:'stable'};
  const update=patch=>{fixture={...JSON.parse(fs.readFileSync(fixturePath)),...patch};fs.writeFileSync(fixturePath,JSON.stringify(fixture));};
  const state=()=>JSON.parse(fs.readFileSync(fixturePath));
  const tunnelNodes=new Map();
  const sockets=new Set();
  const navigation=[];
  const resources=[];
  let heads=0;
  const decode=req=>{
    const auth=req.headers['proxy-authorization'];
    const user=auth ? Buffer.from(auth.slice(6),'base64').toString().split(':')[0] : '';
    return {user,node:state().rules.find(r=>r.value===user)?.policy};
  };
  fs.writeFileSync(path.join(root,'tls.cnf'),'[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=ext\n[dn]\nCN=www.cloudflare.com\n[ext]\nsubjectAltName=DNS:www.cloudflare.com,DNS:api.shared.test\n');
  execFileSync('openssl',['req','-x509','-newkey','rsa:2048','-nodes','-keyout',path.join(root,'key.pem'),'-out',path.join(root,'cert.pem'),'-days','1','-config',path.join(root,'tls.cnf')],{stdio:'ignore'});
  const tls=https.createServer({key:fs.readFileSync(path.join(root,'key.pem')),cert:fs.readFileSync(path.join(root,'cert.pem'))},(req,res)=>{
    const node=tunnelNodes.get(req.socket.remotePort);
    if(req.headers.host==='www.cloudflare.com'){
      const country=state().mode==='country' ? 'JP' : node==='TW' ? 'TW' : 'US';
      const ip=state().mode==='exitChanged' ? '203.0.113.88' : state().mode==='browserExit' && !req.headers['user-agent']?.startsWith('curl') ? '203.0.113.99' : node==='TW' ? '203.0.113.20' : '203.0.113.10';
      res.writeHead(200,{'Content-Type':'text/plain','Cache-Control':'no-store'});res.end(`ip=${ip}\nloc=${country}\n`);return;
    }
    resources.push({kind:req.url,node});
    if(req.url==='/network-failure'){req.socket.destroy();return;}
    res.writeHead(200,{'Content-Type':req.url==='/frame'?'text/html':'application/json','Access-Control-Allow-Origin':'*','Cache-Control':'no-store'});
    if(req.url==='/frame')res.end(`<script>parent.postMessage({frame:${JSON.stringify(node)}},'*')</script>`);
    else res.end(JSON.stringify({node}));
  });
  tls.on('connection',s=>{sockets.add(s);s.on('close',()=>sockets.delete(s));});
  tls.on('upgrade',(req,socket)=>{
    const node=tunnelNodes.get(req.socket.remotePort);resources.push({kind:'websocket',node});
    const accept=crypto.createHash('sha1').update(req.headers['sec-websocket-key']+'258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64');
    socket.write(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`);
    const text=Buffer.from(node || 'unknown');socket.write(Buffer.concat([Buffer.from([0x81,text.length]),text]));
    socket.on('data',data=>{if((data[0]&0x0f)===8)socket.end(Buffer.from([0x88,0]));});
    socket.on('error',()=>{});
  });
  await new Promise(r=>tls.listen(0,'127.0.0.1',r));
  const proxy=http.createServer((req,res)=>{
    const {node}=decode(req);
    if(!node){res.writeHead(407,{'Proxy-Authenticate':'Basic realm="launcher-fixture"','Connection':'close'});res.end();return;}
    let url;try{url=new URL(req.url);}catch{res.writeHead(400);res.end();return;}
    if(!url.hostname.endsWith('.test')){res.writeHead(503);res.end();return;}
    if(req.method==='HEAD'){
      heads++;
      if(state().mode==='offline'){req.socket.destroy();return;}
      const delay=state().mode==='guardSlow' ? 1400 : state().mode==='unstable' && heads%3===2 ? 1200 : 20;
      setTimeout(()=>{res.writeHead(state().mode==='httpError'?503:200,{'Cache-Control':'no-store'});res.end();},delay);return;
    }
    res.writeHead(200,{'Content-Type':url.pathname==='/worker.js'?'application/javascript':'text/html','Cache-Control':'no-store'});
    if(url.pathname==='/worker.js'){res.end("fetch('https://api.shared.test/worker').then(r=>r.json()).then(r=>postMessage(r.node))");return;}
    navigation.push({url:req.url,node});
    res.end(`<title>Fixture Launch</title><h1>Local fixture ${node}</h1><script>
      const iframe=new Promise(r=>addEventListener('message',e=>e.data.frame&&r(e.data.frame)));
      const worker=new Promise(r=>{const w=new Worker('/worker.js');w.onmessage=e=>{w.terminate();r(e.data)}});
      const ws=new Promise(r=>{const w=new WebSocket('wss://api.shared.test/socket');w.onmessage=e=>{r(e.data);w.close()}});
      window.routes=Promise.all([fetch('https://api.shared.test/api').then(r=>r.json()).then(r=>r.node),iframe,worker,ws]);
      </script><iframe src="https://api.shared.test/frame"></iframe>`);
  });
  proxy.on('connection',s=>{sockets.add(s);s.on('close',()=>sockets.delete(s));});
  proxy.on('connect',(req,socket,head)=>{
    socket.on('error',()=>{});
    const {node}=decode(req);
    if(!node){socket.end('HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm="launcher-fixture"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n');return;}
    if(!['www.cloudflare.com:443','api.shared.test:443'].includes(req.url)){socket.end('HTTP/1.1 503 Unavailable\r\n\r\n');return;}
    const upstream=net.connect(tls.address().port,'127.0.0.1',()=>{
      tunnelNodes.set(upstream.localPort,node);socket.write('HTTP/1.1 200 Connection Established\r\n\r\n');
      if(head.length)upstream.write(head);socket.pipe(upstream);upstream.pipe(socket);
    });
    upstream.on('error',()=>socket.destroy());socket.on('close',()=>upstream.destroy());
  });
  await new Promise(r=>proxy.listen(0,'127.0.0.1',r));fixture.port=proxy.address().port;fs.writeFileSync(fixturePath,JSON.stringify(fixture));
  const python=execFileSync('python3',['-c','import sys;print(sys.executable)']).toString().trim();
  const nativeDir=path.join(root,'native');fs.mkdirSync(nativeDir);
  for(const file of ['host.py','agent_host.py','agent_common.py','agent_cli.py','agent-schema.json'])fs.copyFileSync(path.join(__dirname,'../native',file),path.join(nativeDir,file));
  fs.copyFileSync(path.join(__dirname,'../docs/AGENT.md'),path.join(nativeDir,'AGENT.md'));
  const cli=path.join(root,'fixture-cli');fs.writeFileSync(cli,`#!${python}\n`+fs.readFileSync(path.join(__dirname,'fixture_cli.py'),'utf8').split('\n').slice(1).join('\n'));fs.chmodSync(cli,0o700);
  fs.writeFileSync(path.join(nativeDir,'config.json'),JSON.stringify({origin,linker:cli,agent_run_dir:agentRun}));
  const wrapper=path.join(nativeDir,'host');fs.writeFileSync(wrapper,`#!${python}\nimport runpy\nrunpy.run_path(${JSON.stringify(path.join(nativeDir,'host.py'))},run_name='__main__')\n`);fs.chmodSync(wrapper,0o700);
  const agentWrapper=path.join(nativeDir,'agent-host');fs.writeFileSync(agentWrapper,`#!${python}\nimport runpy,sys\nsys.path.insert(0,${JSON.stringify(nativeDir)})\nrunpy.run_path(${JSON.stringify(path.join(nativeDir,'agent_host.py'))},run_name='__main__')\n`);fs.chmodSync(agentWrapper,0o700);
  async function agentCLI(args){
    let result;try{result=await promisify(execFile)(python,[path.join(nativeDir,'agent_cli.py'),...args],{timeout:130000});}catch(error){result=error;}
    assert.ok(result.stdout,'Agent CLI produced no JSON: '+result.stderr);return JSON.parse(result.stdout);
  }
  const contexts=[];const checks=[];
  async function launchBrowser(name){
    const dir=path.join(root,name);fs.mkdirSync(path.join(dir,'NativeMessagingHosts'),{recursive:true});
    fs.writeFileSync(path.join(dir,'NativeMessagingHosts/dev.linker.launcher.json'),JSON.stringify({name:'dev.linker.launcher',description:'Test fixture',path:wrapper,type:'stdio',allowed_origins:[origin]}));
    fs.writeFileSync(path.join(dir,'NativeMessagingHosts/dev.linker.launcher.agent.json'),JSON.stringify({name:'dev.linker.launcher.agent',description:'Agent test fixture',path:agentWrapper,type:'stdio',allowed_origins:[origin]}));
    const context=await chromium.launchPersistentContext(dir,{executablePath:process.env.CHROMIUM_EXECUTABLE,headless:true,viewport:{width:1360,height:1060},ignoreHTTPSErrors:true,
      env:{...process.env,LINKER_FIXTURE_STATE:fixturePath,CURL_CA_BUNDLE:path.join(root,'cert.pem')},
      args:[`--disable-extensions-except=${extension}`,`--load-extension=${extension}`,'--ignore-certificate-errors','--disable-background-networking']});
    contexts.push(context);
    context.on('page',p=>{p.on('pageerror',e=>console.error('PAGE ERROR:',e.message));p.on('console',m=>{if(m.type()==='error')console.error('BROWSER:',m.text());});});
    const page=await context.newPage();await page.goto(origin+'launcher.html');
    await page.waitForFunction(()=>document.querySelector('#status').textContent!=='正在连接本机组件');
    const send=(op,data={})=>page.evaluate(async ({op,data})=>chrome.runtime.sendMessage({op,...data}),{op,data});
    return {context,page,send};
  }
  async function chooseNode(page,id,name){
    await page.locator('#'+id+'Button').click();await page.locator('#nodeDialog').waitFor({state:'visible'});
    await page.locator('#nodeSearch').fill(name);await page.locator(`.node-choice[data-node="${name}"]`).click();await page.locator('#nodeDialog').waitFor({state:'hidden'});
  }
  async function enableAgent(p){
    await p.page.locator('#navSettings').click();await p.page.locator('#agentEnabled').check();
    await p.page.waitForFunction(()=>document.querySelector('#agentStatus').textContent.startsWith('已连接'));
    const id=(await p.send('state')).data.agent.id;await p.page.locator('#navSites').click();return id;
  }
  async function profile(name,node){
    const {context,page,send}=await launchBrowser(name);
    await page.locator('#navSettings').click();await page.locator('#profileLabel').fill(name);await chooseNode(page,'routeNode',node);await page.locator('#activate').click();
    await page.waitForFunction(()=>document.querySelector('#status').textContent==='线路已启用');
    const sw=context.serviceWorkers()[0] || await context.waitForEvent('serviceworker');
    await send('saveSite',{site:{name:'本地测试网站',url:'http://launch.test/',node,country:node}});
    await page.reload();await page.waitForFunction(()=>document.querySelectorAll('.site-card').length===4);
    const cfg=(await send('state')).data.config;
    const site=cfg.sites.find(s=>s.name==='本地测试网站');
    return {context,page,sw,send,site,cfg};
  }
  async function blocked(p,label,patch={},prepare){
    update({mode:'stable',...patch});heads=0;
    if(prepare)await prepare();
    const before=p.context.pages().length;
    const result=await p.send('launch',{id:p.site.id});
    assert.equal(result.ok,false,JSON.stringify(result));assert.equal(p.context.pages().length,before,label+' opened a tab');
    checks.push({name:label,status:'passed',message:result.error});
    console.error('PASS:',label);
  }
  async function openManaged(p) {
    const next=p.context.waitForEvent('page');next.catch(()=>{});
    const result=await p.send('launch',{id:p.site.id});assert.equal(result.ok,true,JSON.stringify(result));
    const page=await next;await page.waitForURL('http://launch.test/');await page.waitForLoadState();
    assert.equal(result.data.guarded,true);
    return page;
  }
  async function expectAutoClose(page,label,trigger) {
    const closed=page.waitForEvent('close',{timeout:24000});closed.catch(()=>{});
    await trigger();await closed;
    checks.push({name:label,status:'passed'});console.error('PASS:',label);
  }
  try{
    const us=await profile('测试 Profile · US','US');
    if(process.argv.includes('--ui-only')){
      const artifacts=path.join(__dirname,'artifacts');fs.mkdirSync(artifacts,{recursive:true});
      const {page}=us;
      await us.send('removeSite',{id:us.site.id});
      await us.send('activate',{node:'US',label:'个人工作空间'});
      await page.reload();await page.waitForFunction(()=>document.querySelectorAll('.site-card').length===3);
      await page.setViewportSize({width:1280,height:860});await page.emulateMedia({reducedMotion:'reduce'});
      assert.ok(await page.locator('.launch').first().evaluate(el=>parseFloat(getComputedStyle(el).fontSize))>=14,'primary action text remains readable');
      await page.screenshot({path:path.join(artifacts,'ui-home-light.png'),fullPage:true});
      await page.keyboard.press('/');assert.equal(await page.locator('#siteSearch').evaluate(el=>el===document.activeElement),true);
      await page.locator('#siteSearch').fill('claude');assert.equal(await page.locator('.site-card').count(),1);
      await page.locator('#siteSearch').fill('no-result');await page.locator('.empty-state').waitFor();
      await page.locator('#siteSearch').fill('');
      await page.locator('.site-card').first().locator('summary').click();
      await page.locator('.site-card').first().locator('.edit').click();
      await page.locator('#siteDialog').waitFor({state:'visible'});
      assert.equal(await page.locator('#dialogTitle').textContent(),'编辑网站');
      await page.screenshot({path:path.join(artifacts,'ui-edit-light.png'),fullPage:true});
      await page.keyboard.press('Escape');assert.equal(await page.locator('#siteDialog').isVisible(),false);
      await page.locator('#navSettings').click();await page.locator('#settingsView').waitFor({state:'visible'});
      assert.match(await page.locator('.route-scope').textContent(),/仅影响当前独立 Profile/);
      assert.match(await page.locator('.route-scope').textContent(),/不会再按普通域名规则/);
      assert.ok(await page.locator('.section-description').first().evaluate(el=>parseFloat(getComputedStyle(el).fontSize))>=14,'settings body text remains readable');
      await page.screenshot({path:path.join(artifacts,'ui-settings-light.png'),fullPage:true});
      const extraNodes=Array.from({length:77},(_,index)=>({name:`demo-${String(index).padStart(3,'0')}`,type:'trojan',source:index%2 ? 'subscription:Airport B' : 'subscription:Airport A'}));
      const regionData=JSON.parse(fs.readFileSync(path.join(root,'regions.json')));
      for(const [index,node] of extraNodes.entries())regionData[node.name]={country:index%2 ? 'US' : 'JP',city:index%2 ? 'Los Angeles' : 'Tokyo',checked_at:new Date().toISOString()};
      fs.writeFileSync(path.join(root,'regions.json'),JSON.stringify(regionData));update({extraNodes,nicknames:{'demo-000':'工作东京专线'}});
      await page.reload();await page.waitForFunction(()=>document.querySelector('#status').textContent==='线路已启用');await page.locator('#navSettings').click();
      await page.locator('#routeNodeButton').click();await page.locator('#nodeDialog').waitFor({state:'visible'});
      assert.match(await page.locator('#nodeResultCount').textContent(),/79 \/ 79/);
      await page.locator('#nodeSearch').fill('工作东京');assert.equal(await page.locator('.node-choice').count(),1);
      await page.locator('.node-star').click();await page.locator('.node-star[aria-pressed=true]').waitFor();
      await page.screenshot({path:path.join(artifacts,'ui-node-picker-search.png'),fullPage:false});
      await page.locator('#nodeSearch').fill('demo-000');assert.equal(await page.locator('.node-choice').count(),1);
      await page.locator('#nodeSearch').press('ArrowDown');await page.keyboard.press('Enter');await page.locator('#nodeDialog').waitFor({state:'hidden'});
      assert.equal(await page.locator('#routeNode').inputValue(),'demo-000');assert.equal((await us.send('state')).data.config.node,'US');
      await page.locator('#routeNodeButton').click();await page.locator('[data-node-tab=favorites]').click();assert.equal(await page.locator('.node-choice').count(),1);
      await page.locator('[data-node-tab=recent]').click();assert.equal(await page.locator('.node-choice').first().getAttribute('data-node'),'demo-000');
      await page.locator('[data-node-tab=all]').click();await page.locator('#nodeCountry').selectOption('JP');await page.locator('#nodeSource').selectOption('subscription:Airport A');
      assert.equal(await page.locator('.node-choice').count(),39);
      await page.screenshot({path:path.join(artifacts,'ui-node-picker-light.png'),fullPage:false});
      for(const width of [820,390,320]){await page.setViewportSize({width,height:844});assert.equal(await page.locator('#nodeDialog').evaluate(el=>el.scrollWidth<=el.clientWidth),true,`node picker overflow at ${width}`);}
      await page.keyboard.press('Escape');assert.equal(await page.locator('#routeNode').inputValue(),'demo-000');
      await page.reload();await page.waitForFunction(()=>document.querySelector('#status').textContent==='线路已启用');await page.locator('#navSettings').click();
      await page.locator('#routeNodeButton').click();await page.locator('[data-node-tab=favorites]').click();assert.equal(await page.locator('.node-choice').count(),1);
      await page.locator('[data-node-tab=all]').click();await page.locator('#nodeSearch').fill('no such route');await page.locator('.node-empty').waitFor();assert.equal(await page.locator('.node-choice').count(),0);
      await page.keyboard.press('Escape');await page.setViewportSize({width:1280,height:860});
      await page.locator('#navSites').click();
      await page.emulateMedia({colorScheme:'dark',reducedMotion:'reduce'});
      await page.screenshot({path:path.join(artifacts,'ui-home-dark.png'),fullPage:true});
      for(const width of [820,390,320]){
        await page.setViewportSize({width,height:844});
        assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),true,`home overflow at ${width}`);
        if(width===390)await page.screenshot({path:path.join(artifacts,'ui-home-narrow.png'),fullPage:true});
        await page.locator('#navSettings').click();
        assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),true,`settings overflow at ${width}`);
        await page.locator('#navSites').click();await page.locator('#addSite').click();
        assert.equal(await page.locator('#siteDialog').evaluate(el=>el.scrollWidth<=el.clientWidth),true,`dialog overflow at ${width}`);
        await page.keyboard.press('Escape');
      }
      await page.setViewportSize({width:1280,height:860});await page.emulateMedia({colorScheme:'light'});
      await page.locator('#scopeHelp').click();await page.locator('#helpDialog').waitFor({state:'visible'});
      assert.match(await page.locator('#helpDialog').textContent(),/不能保证零泄漏/);await page.locator('#closeHelp').click();
      await page.locator('#addSite').click();await page.locator('#siteName').fill('工作资料 · 产品、设计与研发协作空间');await page.locator('#siteUrl').fill('https://a-long-website-address.example.test/');await chooseNode(page,'siteNode','TW');assert.equal(await page.locator('#siteName').inputValue(),'工作资料 · 产品、设计与研发协作空间');
      await page.locator('#siteForm button[type=submit]').click();await page.locator('#siteDialog').waitFor({state:'hidden'});
      await page.waitForFunction(()=>document.querySelectorAll('.site-card').length===4);
      assert.equal(await page.locator('.binding-state').textContent(),'线路不符');
      await page.setViewportSize({width:390,height:844});assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),true,'long title and route mismatch fit a narrow window');
      await page.setViewportSize({width:1280,height:860});
      await page.locator('.site-card').last().locator('summary').click();await page.locator('.site-card').last().locator('.delete').click();
      await page.waitForFunction(()=>document.querySelectorAll('.site-card').length===3);
      const uiChecks=['sidebar and settings navigation','keyboard search and empty state','overflow edit menu and Escape dismissal','website save and remove','light and dark appearance','home and settings fit 820/390/320 px','dialogs fit 820/390/320 px','long titles and visible route mismatch fit a narrow window','guardian boundaries remain accessible','primary and settings text remain at least 14 px','profile-wide fixed-route scope is explained in settings','79 routes searchable by nickname and original name','country and subscription filters combine correctly','favorites and recent selections persist locally','keyboard route choice and Escape cancellation','choosing a route does not apply it or switch live traffic','nested website route picker preserves form fields','route picker fits 820/390/320 px and handles no matches'];
      const report={passed:uiChecks.length,failed:0,checks:uiChecks,fixture:'isolated Chromium profile and synthetic nodes; no real user data'};
      fs.writeFileSync(path.join(artifacts,'ui-results.json'),JSON.stringify(report,null,2));console.log(JSON.stringify(report,null,2));return;
    }
    const usAgent=await enableAgent(us);
    const publicState=await agentCLI(['status','--profile',usAgent]);assert.equal(publicState.ok,true);assert.equal(publicState.data.profile.node,'US');assert.ok(!JSON.stringify(publicState).includes(us.cfg.identity));
    const routePlan=await agentCLI(['call','profile.activate','--profile',usAgent,'--params',JSON.stringify({node:'TW'})]);assert.equal(routePlan.data.applied,false);assert.equal((await us.send('state')).data.config.node,'US');
    checks.push({name:'opt-in Agent CLI reads safe state and defaults route changes to a no-op preview',status:'passed'});
    const appliedRoute=await agentCLI(['call','profile.activate','--profile',usAgent,'--params',JSON.stringify({node:'US'}),'--if-generation',String(routePlan.data.plan.generation),'--apply']);assert.equal(appliedRoute.ok,true,JSON.stringify(appliedRoute));
    assert.equal((await agentCLI(['status','--profile',usAgent])).data.profile.label,'测试 Profile · US');
    const appliedPolicy=await agentCLI(['call','policy.set','--profile',usAgent,'--params',JSON.stringify({policy:{samples:3,timeout:6,maxMs:2500,maxJitter:1000}}),'--if-generation',String(appliedRoute.data.generation),'--apply']);assert.equal(appliedPolicy.ok,true,JSON.stringify(appliedPolicy));
    checks.push({name:'Agent applies profile route and detection policy through the existing validated settings handlers',status:'passed'});
    const usNewPage=us.context.waitForEvent('page');
    const good=await agentCLI(['call','site.launch','--profile',usAgent,'--params',JSON.stringify({id:us.site.id}),'--apply']);assert.equal(good.ok,true,JSON.stringify(good));assert.equal(good.data.applied,true);
    const launched=await usNewPage;await launched.waitForURL('http://launch.test/');await launched.waitForLoadState();
    const routes=await launched.evaluate(()=>Promise.race([window.routes,new Promise((_,reject)=>setTimeout(()=>reject(new Error('resource probe timeout')),8000))]));assert.deepEqual(routes,['US','US','US','US']);
    checks.push({name:'US profile: page, cross-domain API, iframe, worker, WebSocket',status:'passed'});await launched.close();
    await blocked(us,'offline blocks launch',{mode:'offline'});
    await blocked(us,'HTTP 503 blocks launch',{mode:'httpError'});
    await blocked(us,'unstable latency blocks launch',{mode:'unstable'});
    await blocked(us,'wrong exit country blocks launch',{mode:'country'});
    await blocked(us,'browser/native exit mismatch blocks launch',{mode:'browserExit'});
    await blocked(us,'wrong Linker mode blocks launch',{coreMode:'direct'});
    update({coreMode:'rule'});
    await blocked(us,'stopped Linker core blocks launch',{running:false});
    update({running:true});
    const nativeConfig=path.join(nativeDir,'config.json');
    const originalNativeConfig=fs.readFileSync(nativeConfig);
    await blocked(us,'missing local CLI blocks launch',{},()=>fs.writeFileSync(nativeConfig,JSON.stringify({origin,linker:path.join(root,'missing-cli')})));
    fs.writeFileSync(nativeConfig,originalNativeConfig);
    await blocked(us,'browser proxy override blocks launch',{},()=>us.sw.evaluate(()=>chrome.proxy.settings.set({scope:'regular',value:{mode:'direct'}})));
    await us.send('activate',{node:'US',label:'测试 Profile · US'});
    await us.send('saveSite',{site:{...us.site,node:'TW'}});
    await blocked(us,'wrong bound node blocks launch');
    await us.send('saveSite',{site:us.site});
    update({mode:'stable'});
    const tw=await profile('测试 Profile · TW','TW');
    const twAgent=await enableAgent(tw);
    const connected=await agentCLI(['profiles']);assert.deepEqual(new Set(connected.data.profiles.map(p=>p.id)),new Set([usAgent,twAgent]));
    const siteParams=JSON.stringify({site:{name:'Agent-only website',url:'http://agent-only.test/',node:'US'}});
    const sitePlan=await agentCLI(['call','sites.upsert','--profile',usAgent,'--params',siteParams]);assert.equal(sitePlan.data.applied,false);
    assert.equal((await agentCLI(['sites','--profile',usAgent])).data.sites.length,4);
    const saved=await agentCLI(['call','sites.upsert','--profile',usAgent,'--params',siteParams,'--if-generation',String(sitePlan.data.plan.generation),'--apply']);assert.equal(saved.ok,true,JSON.stringify(saved));
    const savedSite=saved.data.sites.find(site=>site.name==='Agent-only website');assert.ok(savedSite);
    assert.equal((await agentCLI(['sites','--profile',twAgent])).data.sites.length,4);
    const stale=await agentCLI(['call','sites.remove','--profile',usAgent,'--params',JSON.stringify({id:savedSite.id}),'--if-generation',String(sitePlan.data.plan.generation),'--apply']);assert.equal(stale.error.code,'STALE_PLAN');
    const removed=await agentCLI(['call','sites.remove','--profile',usAgent,'--params',JSON.stringify({id:savedSite.id}),'--if-generation',String(saved.data.generation),'--apply']);assert.equal(removed.ok,true);
    checks.push({name:'Agent writes target only the selected browser profile and reject stale plans',status:'passed'});
    const twNewPage=tw.context.waitForEvent('page');
    const goodTW=await tw.send('launch',{id:tw.site.id});assert.equal(goodTW.ok,true,JSON.stringify(goodTW));
    const twPage=await twNewPage;await twPage.waitForURL('http://launch.test/');await twPage.waitForLoadState();assert.deepEqual(await twPage.evaluate(()=>Promise.race([window.routes,new Promise((_,reject)=>setTimeout(()=>reject(new Error('resource probe timeout')),8000))])),['TW','TW','TW','TW']);
    const usAgainPage=us.context.waitForEvent('page');
    const againUS=await us.send('launch',{id:us.site.id});assert.equal(againUS.ok,true,JSON.stringify(againUS));
    const usPage=await usAgainPage;await usPage.waitForURL('http://launch.test/');await usPage.waitForLoadState();assert.deepEqual(await usPage.evaluate(()=>Promise.race([window.routes,new Promise((_,reject)=>setTimeout(()=>reject(new Error('resource probe timeout')),8000))])),['US','US','US','US']);
    checks.push({name:'two independent profiles keep US/TW page and subresource routes isolated',status:'passed'});
    await twPage.close();await usPage.close();
    const artifacts=path.join(__dirname,'artifacts');fs.mkdirSync(artifacts,{recursive:true});
    await us.page.reload();await us.page.waitForFunction(()=>document.querySelector('#status').textContent==='线路已启用');
    await us.page.screenshot({path:path.join(artifacts,'launcher.png'),fullPage:true});
    update({mode:'offline'});
    const tabsBefore=us.context.pages().length;
    await us.page.locator('.site-card').last().locator('.launch').click();
    await us.page.waitForFunction(()=>document.querySelector('#notice').classList.contains('failure'));
    await us.page.waitForFunction(()=>!document.querySelector('.site-card:last-child .launch').disabled);
    assert.equal(us.context.pages().length,tabsBefore);
    await us.page.screenshot({path:path.join(artifacts,'blocked.png'),fullPage:true});
    checks.push({name:'actual launcher button displays blocked result without creating a tab',status:'passed'});
    update({mode:'stable'});
    await us.context.close();
    const restarted=await launchBrowser('测试 Profile · US');
    await restarted.page.waitForFunction(()=>document.querySelector('#agentStatus').textContent.startsWith('已连接'));
    assert.equal((await agentCLI(['status','--profile',usAgent])).data.profile.node,'US');
    checks.push({name:'browser restart reconnects an opted-in Agent profile with the same public ID',status:'passed'});
    const restored=(await restarted.send('state')).data.config;
    assert.equal(restored.identity,us.cfg.identity);assert.equal(restored.node,'US');assert.equal(restored.enabled,true);
    const restoredPage=restarted.context.waitForEvent('page');
    restoredPage.catch(()=>{});
    const restoreLaunch=await restarted.send('launch',{id:us.site.id});assert.equal(restoreLaunch.ok,true,JSON.stringify(restoreLaunch));
    const openedAfterRestart=await restoredPage;await openedAfterRestart.waitForURL('http://launch.test/');await openedAfterRestart.waitForLoadState();
    assert.deepEqual(await openedAfterRestart.evaluate(()=>Promise.race([window.routes,new Promise((_,reject)=>setTimeout(()=>reject(new Error('resource probe timeout')),8000))])),['US','US','US','US']);
    checks.push({name:'restart preserves identity, proxy, saved website and successful route',status:'passed'});
    // Continuously protected tabs, while an unrelated manual tab remains open.
    const manual=await restarted.context.newPage();await manual.goto('http://manual.test/');
    await expectAutoClose(openedAfterRestart,'guard closes an already-open page when Linker mode changes',()=>update({coreMode:'direct'}));
    assert.equal(manual.isClosed(),false);update({coreMode:'rule'});
    checks.push({name:'unmanaged manual tab is not closed by the guardian',status:'passed'});

    let protectedPage=await openManaged({...restarted,site:us.site});
    const popupEvent=restarted.context.waitForEvent('page');popupEvent.catch(()=>{});
    await protectedPage.evaluate(()=>{window.open('http://popup.test/','_blank')});
    const popup=await popupEvent;await popup.waitForURL('http://popup.test/');
    for(let i=0;i<40 && (await restarted.send('state')).data.guard.count<2;i++)await new Promise(r=>setTimeout(r,50));
    assert.equal((await restarted.send('state')).data.guard.count,2);
    const popupClosed=popup.waitForEvent('close',{timeout:24000});popupClosed.catch(()=>{});
    await expectAutoClose(protectedPage,'rule mismatch closes the protected page and its popup family',()=>{const s=state();for(const rule of s.rules)if(rule.value===restored.identity)rule.policy='TW';update({rules:s.rules,revision:s.revision+1});});
    await popupClosed;
    {const s=state();for(const rule of s.rules)if(rule.value===restored.identity)rule.policy='US';update({rules:s.rules,revision:s.revision+1});}

    protectedPage=await openManaged({...restarted,site:us.site});
    console.error('CHECK: DNR quarantine order');
    let currentSW=restarted.context.serviceWorkers()[0];
    async function workerEval(fn){let timer;try{return await Promise.race([currentSW.evaluate(fn),new Promise((_,reject)=>{timer=setTimeout(()=>reject(new Error('service-worker evaluation timed out')),10000);})]);}finally{clearTimeout(timer);}}
    console.error('CHECK: installing delayed-close fixture');
    await workerEval(()=>{globalThis.savedRemove=chrome.tabs.remove;globalThis.closeDelay=false;chrome.tabs.remove=async ids=>{globalThis.closeDelay=true;await new Promise(r=>setTimeout(r,2000));return globalThis.savedRemove(ids);};});
    const proxyClose=protectedPage.waitForEvent('close',{timeout:10000});proxyClose.catch(()=>{});
    const failureTrigger=protectedPage.evaluate(()=>fetch('https://api.shared.test/network-failure').catch(()=>null));failureTrigger.catch(()=>{});
    for(let i=0;i<100 && !await workerEval(()=>globalThis.closeDelay);i++)await new Promise(r=>setTimeout(r,20));
    assert.equal(await workerEval(()=>globalThis.closeDelay),true);
    console.error('CHECK: reading quarantine rules');
    const quarantine=await workerEval(async()=>({proxy:await chrome.proxy.settings.get({incognito:false}),rules:await chrome.declarativeNetRequest.getSessionRules()}));
    assert.equal(quarantine.proxy.value.mode,'fixed_servers');
    assert.ok(quarantine.rules.some(r=>r.action.type==='block' && r.condition.resourceTypes.includes('main_frame') && r.condition.resourceTypes.includes('websocket')));
    console.error('CHECK: probing quarantined page');
    const blockedRequest=await protectedPage.evaluate(()=>Promise.race([fetch('https://api.shared.test/during-trip').then(()=>false).catch(()=>true),new Promise((_,reject)=>setTimeout(()=>reject(new Error('quarantine probe timed out')),5000))]));
    assert.equal(blockedRequest,true);assert.equal(resources.some(r=>r.kind==='/during-trip'),false);
    await proxyClose;await failureTrigger.catch(()=>{});
    await currentSW.evaluate(()=>{chrome.tabs.remove=globalThis.savedRemove;});
    checks.push({name:'DNR blocks new tab requests before asynchronous tab closure',status:'passed'});
    await restarted.send('activate',{node:'US',label:'测试 Profile · US'});

    protectedPage=await openManaged({...restarted,site:us.site});
    await expectAutoClose(protectedPage,'browser proxy override events automatically close guarded pages',()=>currentSW.evaluate(()=>chrome.proxy.settings.set({scope:'regular',value:{mode:'direct'}})));
    await restarted.send('activate',{node:'US',label:'测试 Profile · US'});

    protectedPage=await openManaged({...restarted,site:us.site});
    await expectAutoClose(protectedPage,'live network request errors automatically close guarded pages',()=>protectedPage.evaluate(()=>fetch('https://api.shared.test/network-failure').catch(()=>null)).catch(()=>{}));
    protectedPage=await openManaged({...restarted,site:us.site});
    await expectAutoClose(protectedPage,'native guardian disconnect automatically closes guarded pages',()=>{
      const processes=execFileSync('ps',['-axo','pid=,command=']).toString().split('\n').filter(line=>line.includes(wrapper+' '));
      assert.ok(processes.length>0);for(const line of processes)process.kill(Number(line.trim().split(/\s+/)[0]),'SIGTERM');
    });
    protectedPage=await openManaged({...restarted,site:us.site});
    await expectAutoClose(protectedPage,'ongoing jitter threshold automatically closes guarded pages',()=>update({mode:'guardSlow'}));update({mode:'stable'});
    protectedPage=await openManaged({...restarted,site:us.site});
    await expectAutoClose(protectedPage,'changed exit IP automatically closes guarded pages',()=>update({mode:'exitChanged'}));update({mode:'stable'});

    protectedPage=await openManaged({...restarted,site:us.site});
    await restarted.page.close();
    await manual.evaluate(()=>fetch('https://unrelated.invalid/').catch(()=>null));
    console.error('CHECK: guardian remains active with launcher closed for 35 seconds');
    await new Promise(r=>setTimeout(r,35000));
    if(protectedPage.isClosed()) {
      const diagnostic=await restarted.context.newPage();await diagnostic.goto(origin+'launcher.html');
      console.error('UNEXPECTED GUARD CLOSE:',JSON.stringify(await diagnostic.evaluate(()=>chrome.storage.local.get('guardIncident'))));
    }
    assert.equal(protectedPage.isClosed(),false);
    await expectAutoClose(protectedPage,'background guardian survives launcher closure and detects later outage',()=>update({mode:'offline'}));update({mode:'stable'});
    restarted.page=await restarted.context.newPage();await restarted.page.goto(origin+'launcher.html');
    restarted.send=(op,data={})=>restarted.page.evaluate(async({op,data})=>chrome.runtime.sendMessage({op,...data}),{op,data});
    await restarted.page.waitForFunction(()=>document.querySelector('#guardIncident').textContent.includes('已关闭'));
    assert.equal((await restarted.send('state')).data.guard.count,0);
    await restarted.page.screenshot({path:path.join(artifacts,'guard-closed.png'),fullPage:true});
    assert.equal(manual.isClosed(),false);
    await restarted.page.locator('#navSettings').click();await restarted.page.locator('#agentEnabled').uncheck();
    await restarted.page.waitForFunction(()=>document.querySelector('#agentStatus').textContent==='接口已关闭');
    const disconnected=await agentCLI(['status','--profile',usAgent]);assert.equal(disconnected.ok,false);assert.equal((await restarted.send('state')).data.config.node,'US');assert.equal(manual.isClosed(),false);
    checks.push({name:'turning Agent access off disconnects the interface without changing the active route or manual tabs',status:'passed'});
    checks.push({name:'guard incident is persisted and displayed after reopening launcher',status:'passed'});

    protectedPage=await openManaged({...restarted,site:us.site});
    const stopSession=await restarted.context.newCDPSession(restarted.page);
    const versions=[];stopSession.on('ServiceWorker.workerVersionUpdated',event=>versions.push(...event.versions));
    await stopSession.send('ServiceWorker.enable');
    for(let i=0;i<50 && !versions.some(v=>v.scriptURL===origin+'background.js');i++)await new Promise(r=>setTimeout(r,50));
    const version=versions.filter(v=>v.scriptURL===origin+'background.js').at(-1);assert.ok(version);
    await expectAutoClose(protectedPage,'service-worker restart invalidates and closes previously guarded tabs',async()=>{
      await stopSession.send('ServiceWorker.stopWorker',{versionId:version.versionId});
      await restarted.send('state');
    });
    await stopSession.detach();
    assert.equal(manual.isClosed(),false);
    const report={browser:us.context.browser().version(),fixture:'isolated Chromium profiles; local proxy/websites; synthetic Linker CLI; no real user profile',passed:checks.length,failed:0,checks,navigation,resources};
    fs.writeFileSync(path.join(artifacts,'e2e-results.json'),JSON.stringify(report,null,2));console.log(JSON.stringify(report,null,2));
  }catch(error){console.error(JSON.stringify({checks,navigation,resources},null,2));throw error;}finally{
    for(const context of contexts)await context.close().catch(()=>{});
    for(const socket of sockets)socket.destroy();
    proxy.closeAllConnections();tls.closeAllConnections();
    await new Promise(r=>proxy.close(r));await new Promise(r=>tls.close(r));
    fs.rmSync(root,{recursive:true,force:true});
    fs.rmSync(agentRun,{recursive:true,force:true});
  }
})().catch(error=>{console.error(error);process.exitCode=1});
