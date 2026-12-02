import {checkIfoodCoverage} from './ifood-coverage.mjs';
import {asaasWallet} from './asaas-managed.mjs';
const providers=new Set(['asaas_production','asaas_sandbox','ifood_production','ifood_test','pagbank_production','pagbank_sandbox','mercadopago_production','mercadopago_test','99food_production','99food_sandbox']);
const origin='https://admin.pitacco.com.br';
export function createCandidateTest({url,serviceKey,asaasLegacy,asaasEnvironment,ifoodLegacy,rotationEnabled=false,fetcher=fetch}){
 return async req=>{
  const headers={'cache-control':'no-store, private','vary':'Origin, Authorization','access-control-allow-origin':origin,'access-control-allow-methods':'POST, OPTIONS','access-control-allow-headers':'authorization, apikey, content-type, x-client-info, x-supabase-api-version'};
  const reply=(status,body)=>Response.json(body,{status,headers});
  if(req.headers.get('origin')!==origin)return reply(403,{error:'Origem inválida'});
  if(req.method==='OPTIONS')return new Response(null,{status:204,headers});
  if(req.method!=='POST')return reply(405,{error:'Método inválido'});
  const bearer=req.headers.get('authorization')||'';
  if(!/^Bearer [^\s]+$/.test(bearer)||bearer==='Bearer '+serviceKey)return reply(401,{error:'Sessão necessária'});
  if(!url||!serviceKey)return reply(503,{error:'Serviço indisponível'});
  const rpc=(name,body,auth)=>fetcher(new URL('/rest/v1/rpc/'+name,url),{method:'POST',redirect:'error',signal:AbortSignal.timeout(7000),headers:{apikey:serviceKey,authorization:auth,'content-type':'application/json'},body:JSON.stringify(body)});
  try{
   // Auth service validates token; status RPC checks owner + AAL2 in DB.
   const user=await fetcher(new URL('/auth/v1/user',url),{headers:{apikey:serviceKey,authorization:bearer},redirect:'error',signal:AbortSignal.timeout(7000)});
   if(!user.ok)return reply(401,{error:'Sessão inválida'});
   const gate=await rpc('pitacco_provider_candidate_status',{},bearer);
   if(!gate.ok)return reply(403,{error:'Acesso exclusivo do proprietário com 2FA'});
   const raw=await req.text();if(raw.length>1024)return reply(400,{error:'Dados inválidos'});
   let input;try{input=JSON.parse(raw)}catch{return reply(400,{error:'Dados inválidos'})}
   const p=input?.provider,action=input?.action??'test';
   if(!['test','activate','rollback','coverage'].includes(action))return reply(400,{error:'Ação inválida'});
   if(!providers.has(p))return reply(400,{error:'Integração inválida'});
   if(action==='coverage'){
    if(!['ifood_production','ifood_test'].includes(p))return reply(400,{error:'Integração inválida'});
    const legacy=ifoodLegacy?.[p];
    if(!legacy?.client_id||!legacy?.client_secret)return reply(409,{error:'Configuração atual não disponível para comparação'});
    const [stored,linked]=await Promise.all([
     rpc('pitacco_provider_candidate_read',{p_provider:p},'Bearer '+serviceKey),
     rpc('pitacco_ifood_candidate_scope',{p_test:p==='ifood_test'},'Bearer '+serviceKey)
    ]);
    if(!stored.ok||!linked.ok)return reply(503,{error:'Consulta indisponível'});
    const candidate=await stored.json(),merchants=await linked.json();
    if(!candidate?.credentials)return reply(409,{error:'Salve a credencial primeiro'});
    if(!Array.isArray(merchants)||merchants.length>20)return reply(409,{error:'Escopo maior que o limite de verificação; revisão administrativa necessária'});
    const result=await checkIfoodCoverage({candidate,legacy,merchants,fetcher});
    return reply(200,{provider:p,revision:candidate.revision,...result,active:false,checked_at:new Date().toISOString()});
   }
   if(action!=='test'){
    if(p!=='asaas_production'||!rotationEnabled||asaasEnvironment!=='production')return reply(409,{error:'Ativação ainda não liberada neste ambiente'});
    const actor=(await user.json())?.id;
    if(typeof actor!=='string'||! /^[a-f0-9-]{36}$/i.test(actor))return reply(401,{error:'Sessão inválida'});
    const a=await rpc('pitacco_asaas_managed_runtime',{},'Bearer '+serviceKey);
    if(!a.ok)return reply(503,{error:'Cofre indisponível'});
    const managed=await a.json();
    const current=managed===null?asaasLegacy:managed?.current;
    let candidate=null,next=managed?.previous;
    if(action==='activate'){
     const q=await rpc('pitacco_provider_candidate_read',{p_provider:p},'Bearer '+serviceKey);
     if(!q.ok)return reply(503,{error:'Cofre indisponível'});
     candidate=await q.json();next=candidate?.credentials;
    }
    if(!current?.api_key||!next?.api_key||!current?.webhook_token||next.webhook_token!==current.webhook_token)return reply(409,{error:'A rotação exige a credencial anterior válida e o mesmo token de webhook'});
    const [oldWallet,newWallet]=await Promise.all([asaasWallet(current.api_key,fetcher),asaasWallet(next.api_key,fetcher)]);
    if(oldWallet!==newWallet)return reply(409,{error:'A credencial pertence a outra carteira Asaas'});
    const saved=await rpc('pitacco_asaas_rotation_commit',{p_actor:actor,p_action:action,p_expected:managed?.revision??null,p_candidate:candidate?.revision??null,p_legacy:managed===null?current:null},'Bearer '+serviceKey);
    if(!saved.ok)return reply(409,{error:'Configuração alterada ou indisponível. Verifique novamente.'});
    return reply(200,{provider:p,active:true,action,checked_at:new Date().toISOString()});
   }
   if(p.startsWith('99food_')||p==='pagbank_production')return reply(409,{error:'Teste depende da validação oficial do ambiente',authenticated:false,active:false});
   const stored=await rpc('pitacco_provider_candidate_read',{p_provider:p},'Bearer '+serviceKey);
   if(!stored.ok)return reply(503,{error:'Cofre indisponível'});
   const candidate=await stored.json();const c=candidate?.credentials;
   if(!c)return reply(409,{error:'Salve uma credencial primeiro'});
   let ok=false;
   if(p.startsWith('asaas_')){
    const base=p==='asaas_production'?'https://api.asaas.com/v3':'https://api-sandbox.asaas.com/v3';
    const r=await fetcher(base+'/finance/balance',{headers:{access_token:c.api_key,accept:'application/json','user-agent':'Pitacco/1.0'},redirect:'error',signal:AbortSignal.timeout(10000)});
    ok=r.ok;if(r.body)await r.body.cancel();
   }else if(p==='pagbank_sandbox'){
    const r=await fetcher('https://sandbox.api.pagseguro.com/oauth2/application/'+encodeURIComponent(c.client_id),{headers:{authorization:'Bearer '+c.api_token,accept:'application/json'},redirect:'error',signal:AbortSignal.timeout(10000)});
    ok=r.ok;if(r.body)await r.body.cancel();
   }else if(p.startsWith('mercadopago_')){
    const r=await fetcher('https://api.mercadopago.com/v1/payment_methods',{headers:{authorization:'Bearer '+c.access_token,accept:'application/json'},redirect:'error',signal:AbortSignal.timeout(10000)});
    ok=r.ok;if(r.body)await r.body.cancel();
   }else{
    const r=await fetcher('https://merchant-api.ifood.com.br/authentication/v1.0/oauth/token',{method:'POST',body:new URLSearchParams({grantType:'client_credentials',clientId:c.client_id,clientSecret:c.client_secret}),redirect:'error',signal:AbortSignal.timeout(10000)});
    ok=r.ok&&typeof (await r.json()).accessToken==='string';
   }
   return reply(200,{provider:p,revision:candidate.revision,authenticated:ok,active:false,checked_at:new Date().toISOString()});
  }catch{return reply(503,{error:'Não foi possível testar a conexão'});}
 };
}
