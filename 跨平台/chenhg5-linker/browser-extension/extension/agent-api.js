import {makeSite} from './core.js';

const PARAMS={
  'profile.get':[], 'nodes.list':[], 'sites.list':[],
  'profile.activate':['node','label'], 'profile.restore':[], 'sites.upsert':['site'],
  'sites.remove':['id'], 'policy.set':['policy'], 'guard.set':['enabled'], 'site.launch':['id']
};
const OP={'profile.activate':'activate','profile.restore':'deactivate','sites.upsert':'saveSite','sites.remove':'removeSite','policy.set':'savePolicy','guard.set':'setGuard','site.launch':'launch'};
const fail=(code,message)=>{const error=new Error(message);error.code=code;throw error;};
const object=value=>value && typeof value==='object' && !Array.isArray(value);

export function createAgentAPI({state,dispatch,profile}) {
  return async (request,authorized=()=>true)=>{
    try {
      if(!authorized())fail('ACCESS_DISABLED','This Agent channel is no longer authorized');
      if(!object(request) || request.version!==1 || typeof request.method!=='string' || !Object.hasOwn(PARAMS,request.method))fail('UNSUPPORTED_METHOD','Use linker-launcher schema for supported API methods');
      if(Object.keys(request).some(key=>!['version','method','params','apply','ifGeneration'].includes(key)))fail('INVALID_ARGUMENT','Unexpected request fields');
      const params=request.params===undefined ? {} : request.params;const method=request.method;
      if(!object(params) || Object.keys(params).some(key=>!PARAMS[method].includes(key)) || typeof (request.apply===undefined ? false : request.apply)!=='boolean')fail('INVALID_ARGUMENT','Unexpected or invalid parameters');
      if(request.ifGeneration!=null && (!Number.isSafeInteger(request.ifGeneration) || request.ifGeneration<0))fail('INVALID_ARGUMENT','ifGeneration must be a nonnegative integer');
      const current=await state();const cfg=current.config;
      const publicProfile={id:await profile(),label:cfg.label,enabled:cfg.enabled,node:cfg.node,generation:cfg.generation || 0,guardEnabled:cfg.guardEnabled};
      if(method==='profile.get')return {ok:true,data:{profile:publicProfile,policy:cfg.policy,guard:current.guard,core:{running:current.snapshot?.running || false,mode:current.snapshot?.mode || null},proxyControl:current.proxyControl,error:current.error || null}};
      if(method==='nodes.list')return {ok:true,data:{nodes:current.snapshot?.nodes || [],error:current.error || null}};
      if(method==='sites.list')return {ok:true,data:{sites:cfg.sites,generation:cfg.generation || 0}};
      if(current.error && method==='profile.activate')fail('NOT_READY',current.error);
      if(method==='profile.activate'){
        if(typeof params.node!=='string' || !current.snapshot?.nodes.some(node=>node.name===params.node))fail('INVALID_NODE','Choose an exact node name from nodes.list');
        if(params.label!=null && (typeof params.label!=='string' || !params.label.trim() || params.label.length>40))fail('INVALID_ARGUMENT','label must contain 1–40 characters');
      }
      if(method==='sites.upsert'){
        const site=params.site;
        if(!object(site) || Object.keys(site).some(key=>!['id','name','url','healthUrl','node','country'].includes(key)))fail('INVALID_ARGUMENT','Unexpected website fields');
        if(site.id && !cfg.sites.some(item=>item.id===site.id))fail('NOT_FOUND','Website ID does not exist; omit id to create a website');
        if(site.node && !current.snapshot?.nodes.some(node=>node.name===site.node))fail('INVALID_NODE','Website node must be an exact name from nodes.list');
        makeSite(site,site.id || 'preview');
        if(!site.id && cfg.sites.length>=50)fail('LIMIT_REACHED','At most 50 websites can be saved');
      }
      if(['sites.remove','site.launch'].includes(method) && (typeof params.id!=='string' || !cfg.sites.some(site=>site.id===params.id)))fail('NOT_FOUND','Use an exact website ID from sites.list');
      if(method==='guard.set' && typeof params.enabled!=='boolean')fail('INVALID_ARGUMENT','enabled must be boolean');
      if(method==='policy.set'){
        const policy=params.policy;
        if(!object(policy) || Object.keys(policy).some(key=>!['samples','timeout','maxMs','maxJitter'].includes(key)))fail('INVALID_ARGUMENT','Unexpected policy fields');
        for(const [key,min,max] of [['samples',3,5],['timeout',2,10],['maxMs',100,10000],['maxJitter',50,5000]])if(!Number.isInteger(policy[key]) || policy[key]<min || policy[key]>max)fail('INVALID_ARGUMENT',`${key} must be an integer between ${min} and ${max}`);
      }
      if(request.ifGeneration!=null && request.ifGeneration!==(cfg.generation || 0))fail('STALE_PLAN','Profile settings changed; read state and create a new plan');
      const mayClose=['profile.activate','profile.restore','policy.set','guard.set','sites.remove','sites.upsert'].includes(method);
      if(!request.apply)return {ok:true,data:{applied:false,plan:{method,profile:publicProfile.id,generation:cfg.generation || 0,params,protectedTabs:current.guard?.count || 0,mayCloseProtectedTabs:mayClose,opensWebsite:method==='site.launch',note:'No changes applied. Use --apply to execute. Route/policy/binding changes can close affected protected tabs and discard unsaved page state.'}}};
      if(!authorized())fail('ACCESS_DISABLED','Agent access was disabled or disconnected before execution');
      const command={op:OP[method],...params,expectedGeneration:request.ifGeneration ?? cfg.generation ?? 0,isAgentAuthorized:authorized};
      if(method==='profile.activate' && params.label==null)command.label=cfg.label;
      const result=await dispatch(command);
      const after=await state();
      return {ok:true,data:{applied:true,result,generation:after.config.generation || 0,...(method==='sites.upsert' ? {sites:after.config.sites} : {})}};
    }catch(error){return {ok:false,error:{code:error.code || 'OPERATION_FAILED',message:error.message || 'Agent operation failed'}};}
  };
}
