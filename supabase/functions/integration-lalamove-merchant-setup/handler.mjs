import {sealCredentials} from '../_shared/integration-credential-crypto.mjs';
import {validLalamoveCredentials,probeMerchantLalamove} from '../_shared/integration-lalamove-merchant.mjs';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
async function bounded(request){
 const reader=request.body?.getReader();if(!reader)throw Error('invalid_body');let size=0,raw='';const d=new TextDecoder('utf-8',{fatal:true});
 try{while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>8192)throw Error('invalid_body');raw+=d.decode(value,{stream:true})}return JSON.parse(raw+d.decode())}finally{await reader.cancel().catch(()=>{});reader.releaseLock()}
}
export function createMerchantLalamoveSetup({supabaseUrl,publicKey,serviceKey,keyId,masterKey,fetcher=fetch}){
 async function rpc(name,body,auth,key){return fetcher(new URL('/rest/v1/rpc/'+name,supabaseUrl),{method:'POST',headers:{authorization:auth,apikey:key,'content-type':'application/json'},body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(6000)})}
 return async request=>{
  const origin=request.headers.get('origin'),headers={'cache-control':'no-store','vary':'Origin','x-content-type-options':'nosniff'};
  if(['https://app.pitacco.com.br','https://admin.pitacco.com.br'].includes(origin)){headers['access-control-allow-origin']=origin;headers['access-control-allow-methods']='POST, OPTIONS';headers['access-control-allow-headers']='authorization, apikey, content-type, x-client-info, x-supabase-api-version'}
  const reply=(status,body)=>Response.json(body,{status,headers});
  if(origin&&!['https://app.pitacco.com.br','https://admin.pitacco.com.br'].includes(origin))return reply(403,{error:'Origem não autorizada.'});
  if(request.method==='OPTIONS')return new Response(null,{status:204,headers});
  if(request.method!=='POST')return reply(405,{error:'Método indisponível.'});
  if(!supabaseUrl||!publicKey||!serviceKey||!keyId||!(masterKey instanceof Uint8Array)||masterKey.length!==32)return reply(503,{error:'Configuração indisponível.'});
  const auth=request.headers.get('authorization');
  if(!auth||!/^Bearer [^\s]+$/.test(auth)||auth==='Bearer '+serviceKey)return reply(401,{error:'Sessão de gestor necessária.'});
  let input;try{input=await bounded(request)}catch{return reply(400,{error:'Solicitação inválida.'})}
  if(!input||Object.keys(input).some(k=>!['store_id','environment','expected_revision','fields','confirmed'].includes(k))||!uuid.test(input.store_id||'')||input.expected_revision!==0||input.confirmed!==true||!['sandbox','production'].includes(input.environment)||!validLalamoveCredentials(input.fields,input.environment))return reply(400,{error:'Confira o ambiente, as credenciais e a autorização.'});
  if(origin==='https://admin.pitacco.com.br'&&input.environment!=='sandbox')return reply(403,{error:'Control Center restrito ao ambiente de teste nesta ferramenta.'});
  try{
   const r=await rpc('pitacco_lalamove_merchant_setup_claim',{p_store:input.store_id,p_environment:input.environment,p_revision:0},auth,publicKey);
   if(!r.ok)return reply(403,{error:'Configuração não autorizada ou indisponível.'});
   const c=await r.json();if(!uuid.test(c?.claim||'')||c.store_id!==input.store_id||c.environment!==input.environment||c.revision!==1)return reply(503,{error:'Autorização não confirmada.'});
   let probe;try{probe=await probeMerchantLalamove(input.fields,input.environment,{fetcher})}catch{return reply(422,{error:'A Lalamove não confirmou a autenticação. Confira suas credenciais.'})}
   const envelope=await sealCredentials(input.fields,{provider:'lalamove',environment:input.environment,storeId:input.store_id,revision:1},keyId,masterKey);
   const commit=await rpc('pitacco_lalamove_merchant_setup_commit',{p_claim:c.claim,p_store:input.store_id,p_environment:input.environment,p_fingerprint:probe.accountFingerprint,p_city_count:probe.cities.length,p_key_id:envelope.key_id,p_iv:envelope.iv,p_ciphertext:envelope.ciphertext},'Bearer '+serviceKey,serviceKey);
   if(!commit.ok)return reply(409,{error:'Gravação não confirmada. A conta pode já estar vinculada a outra loja; confira a situação.'});
   const result=await commit.json();if(result?.configured!==true||result.revision!==1||result.dispatch_enabled!==false)return reply(503,{error:'Gravação não confirmada.'});
   return reply(200,{configured:true,environment:input.environment,revision:1,authenticated:true,city_count:probe.cities.length,webhook_verified:false,dispatch_enabled:false});
  }catch{return reply(503,{error:'Configuração temporariamente indisponível.'})}
  finally{if(input?.fields){input.fields.api_key='';input.fields.api_secret=''}}
 };
}
