const AGENT_HOST='dev.linker.launcher.agent';
const RETRY='launcher-agent-reconnect';

export class AgentControl {
  constructor(chrome,{config,dispatch}) {
    this.chrome=chrome;this.config=config;this.dispatch=dispatch;this.port=null;this.status='disabled';this.error='';
    chrome.alarms.onAlarm.addListener(alarm=>{if(alarm.name===RETRY && this.settings?.enabled && !this.port)this.connect();});
    this.ready=this.initialize();
  }
  async initialize() {
    const saved=(await this.chrome.storage.local.get('agentAccess')).agentAccess;
    this.settings={id:/^p_[a-f0-9]{32}$/.test(saved?.id || '') ? saved.id : `p_${crypto.randomUUID().replaceAll('-','')}`,enabled:saved?.enabled===true};
    await this.chrome.storage.local.set({agentAccess:this.settings});
    if(this.settings.enabled)await this.connect();
  }
  async connect() {
    if(this.port || !this.settings.enabled)return;
    this.status='connecting';this.error='';
    let port;
    try {
      const cfg=await this.config();
      if(this.port || !this.settings.enabled)return;
      port=this.chrome.runtime.connectNative(AGENT_HOST);this.port=port;
      port.onMessage.addListener(message=>{
        if(port!==this.port)return;
        if(message?.kind==='agentReady'){this.status='connected';return;}
        if(message?.kind==='agentError'){this.status='error';this.error=message.message || '本机 Agent 接口不可用';return;}
        if(message?.kind!=='agentRequest' || typeof message.id!=='string')return;
        this.dispatch(message.request,()=>port===this.port && this.settings.enabled).then(result=>{if(port===this.port)port.postMessage({kind:'agentResult',id:message.id,result});}).catch(()=>{
          if(port===this.port)port.postMessage({kind:'agentResult',id:message.id,result:{ok:false,error:{code:'INTERNAL_ERROR',message:'Agent operation failed; inspect state before retrying a write'}}});
        });
      });
      port.onDisconnect.addListener(()=>{
        const error=this.chrome.runtime.lastError;
        if(port!==this.port)return;
        this.port=null;this.status=this.settings.enabled ? 'error' : 'disabled';
        if(this.settings.enabled){this.error ||= error?.message ? '本机 Agent 组件连接中断，请检查安装' : '本机 Agent 组件已断开';this.chrome.alarms.create(RETRY,{delayInMinutes:.5});}
      });
      port.postMessage({kind:'agentHello',profile:{id:this.settings.id,label:cfg.label,version:this.chrome.runtime.getManifest().version}});
    }catch{
      this.port=null;this.status='error';this.error='无法连接本机 Agent 组件，请重新安装本机组件';
      if(this.settings.enabled)this.chrome.alarms.create(RETRY,{delayInMinutes:.5});
      try{port?.disconnect();}catch{}
    }
  }
  async setEnabled(enabled) {
    await this.ready;
    if(typeof enabled!=='boolean')throw new Error('Agent 接口开关无效');
    this.settings.enabled=enabled;await this.chrome.storage.local.set({agentAccess:this.settings});
    await this.chrome.alarms.clear(RETRY);
    if(enabled)await this.connect();
    else{const port=this.port;this.port=null;this.status='disabled';this.error='';try{port?.disconnect();}catch{}}
    return this.state();
  }
  updateLabel(label) {try{this.port?.postMessage({kind:'agentLabel',label});}catch{}}
  async state() {await this.ready;return {...this.settings,status:this.status,error:this.error};}
}
