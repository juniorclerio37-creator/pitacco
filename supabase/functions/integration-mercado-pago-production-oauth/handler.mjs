import {openCredentials,sealCredentials} from '../_shared/integration-credential-crypto.mjs';
import {prepareMercadoPagoSandboxAuthorization,hashMercadoPagoState} from '../_shared/mercado-pago-oauth.mjs';
import {exchangeMercadoPagoProductionCode} from '../_shared/mercado-pago-production-oauth.mjs';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const validUuid=v=>typeof v==='string'&&uuid.test(v);
const ORIGIN='https://app.pitacco.com.br';
const context=(storeId,revision)=>({provider:'mercado-pago',environment:'production',storeId,revision});
export function createMercadoPagoProductionOAuth({enabled,supabaseUrl,publicKey,serviceKey,keyId,masterKey,fetcher=fetch,now=Date.now}){
 return async request=>{
  const cors={'access-control-allow-origin':ORIGIN,'access-control-allow-methods':'POST, OPTIONS','access-control-allow-headers':'authorization, apikey, content-type, x-client-info','vary':'Origin','cache-control':'no-store','referrer-policy':'no-referrer'};
  const reply=(status,body)=>new Response(JSON.stringify(body),{status,headers:{...cors,'content-type':'application/json'}});
  if(request.headers.get('origin')!==ORIGIN)return reply(403,{error:'origin_not_allowed'});
  if(request.method==='OPTIONS')return new Response(null,{status:204,headers:cors});
  if(request.method!=='POST')return reply(405,{error:'method_not_allowed'});
  if(!enabled||!supabaseUrl||!publicKey||!serviceKey||!keyId||!(masterKey instanceof Uint8Array)||masterKey.length!==32)return reply(503,{error:'production_pilot_unavailable'});
  const auth=request.headers.get('authorization');
  if(!auth||!/^Bearer [^\s]{1,8192}$/.test(auth)||auth==='Bearer '+serviceKey)return reply(401,{error:'authentication_required'});
  if(!/^application\/json(?:;|$)/i.test(request.headers.get('content-type')||''))return reply(415,{error:'invalid_content_type'});
  let input;
  try{
   const reader=request.body?.getReader();
   if(!reader)throw Error('empty');
   let size=0,parts=[];
   while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>8192){await reader.cancel();return reply(413,{error:'payload_too_large'})}parts.push(value)}
   const buf=new Uint8Array(size);let offset=0;for(const p of parts){buf.set(p,offset);offset+=p.length}
   input=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(buf));
  }catch{return reply(400,{error:'invalid_request'})}
  if(!input||Object.getPrototypeOf(input)!==Object.prototype||!validUuid(input.store_id)||!['start','complete','status'].includes(input.action))return reply(400,{error:'invalid_request'});
  const complete=input.action==='complete';
  if(Object.keys(input).sort().join(',')!==(complete?'action,code,state,store_id':'action,store_id')||(complete&&(typeof input.code!=='string'||!input.code.length||input.code.length>4096||/\s/.test(input.code)||typeof input.state!=='string'||!/^[A-Za-z0-9_-]{43}$/.test(input.state))))return reply(400,{error:'invalid_request'});
  const rpc=async(name,body,user=false)=>{
   const response=await fetcher(new URL('/rest/v1/rpc/'+name,supabaseUrl),{method:'POST',headers:{apikey:user?publicKey:serviceKey,authorization:user?auth:'Bearer '+serviceKey,'content-type':'application/json'},body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(6000)});
   if(!response.ok)throw Error('rpc_rejected');
   return response.json();
  };
  let scope;
  try{scope=await rpc('pitacco_mp_production_oauth_authorize',{p_store:input.store_id},true)}catch{return reply(403,{error:'authorization_required'})}
  if(!validUuid(scope?.actor)||!validUuid(scope?.session_id)||scope.store_id!==input.store_id)return reply(403,{error:'authorization_required'});
  const ids={p_store:input.store_id,p_actor:scope.actor,p_session:scope.session_id};
  const unpack=async(e,c)=>{
   if(e?.key_id!==keyId)throw Error('key_unavailable');
   return openCredentials(e,c,async()=>masterKey);
  };
  const platform=async()=>{
   const e=await rpc('pitacco_mp_production_oauth_envelope',ids);
   if(!Number.isSafeInteger(e?.revision)||e.revision<1)throw Error('platform_unavailable');
   return {revision:e.revision,fields:await unpack(e,context(null,e.revision))};
  };
  try{
   if(input.action==='status'){
    const s=await rpc('pitacco_mp_production_oauth_status',{p_store:input.store_id},true);
    const pending=await rpc('pitacco_mp_production_oauth_pending_status',{p_store:input.store_id},true);
    return reply(200,{connected:s?.connected===true,configured:s?.configured===true,expires_at:s?.expires_at||null,pending:pending?.pending_confirmation===true?pending:null,environment:'production',payments_enabled:false,split_enabled:false});
   }
   if(input.action==='start'){
    const p=await platform();
    const a=await prepareMercadoPagoSandboxAuthorization(p.fields);
    const e=await sealCredentials({oauth_verifier:a.verifier,state_hash:a.state_hash,actor:scope.actor,session_id:scope.session_id,platform_revision:String(p.revision)},context(input.store_id,1),keyId,masterKey);
    const saved=await rpc('pitacco_mp_production_oauth_start',{...ids,p_platform_revision:p.revision,p_state_hash:a.state_hash,p_key_id:e.key_id,p_iv:e.iv,p_ciphertext:e.ciphertext});
    if(saved?.started!==true||!validUuid(saved.claim))throw Error('start_unconfirmed');
    return reply(200,{authorization_url:a.authorization_url,expires_in_seconds:a.expires_in_seconds,environment:'production'});
   }
   const hash=await hashMercadoPagoState(input.state);
   const c=await rpc('pitacco_mp_production_oauth_consume',{...ids,p_state_hash:hash});
   if(!validUuid(c?.claim)||!Number.isSafeInteger(c.platform_revision)||c.platform_revision<1)throw Error('claim_invalid');
   const v=await unpack(c,context(input.store_id,1));
   if(v.state_hash!==hash||v.actor!==scope.actor||v.session_id!==scope.session_id||v.platform_revision!==String(c.platform_revision))throw Error('claim_invalid');
   const p=await platform();
   if(p.revision!==c.platform_revision)throw Error('platform_changed');
   const fields=await exchangeMercadoPagoProductionCode({client_id:p.fields.client_id,client_secret:p.fields.client_secret,code:input.code,verifier:v.oauth_verifier},{fetcher,now:now()});
   // Independently authenticate the seller token before committing it.
   const identity=await fetcher('https://api.mercadopago.com/users/me',{headers:{authorization:'Bearer '+fields.access_token,accept:'application/json'},redirect:'error',signal:AbortSignal.timeout(6000)});
   if(!identity.ok)throw Error('identity_unconfirmed');
   const user=await identity.json();
   const uid=typeof user?.id==='number'&&Number.isSafeInteger(user.id)?String(user.id):user?.id;
   if(uid!==fields.merchant_user_id)throw Error('identity_mismatch');
   const e=await sealCredentials(fields,context(input.store_id,1),keyId,masterKey);
   const email=typeof user?.email==='string'?user.email:'';
   const parts=email.split('@');
   const hint=parts.length===2&&/^[a-zA-Z0-9._+-]+$/.test(parts[0])&&/^[a-zA-Z0-9.-]+$/.test(parts[1])&&parts[1].length<200?parts[0].slice(0,2)+'***@'+parts[1]:'';
   const saved=await rpc('pitacco_mp_production_oauth_stage',{...ids,p_claim:c.claim,p_merchant_user_id:fields.merchant_user_id,p_account_hint:hint,p_expires_at:fields.expires_at,p_key_id:e.key_id,p_iv:e.iv,p_ciphertext:e.ciphertext});
   if(saved?.pending_confirmation!==true||saved.claim_id!==c.claim||saved.merchant_user_id!==uid)throw Error('stage_unconfirmed');
   return reply(200,{connected:false,pending_confirmation:true,environment:'production',payments_enabled:false,split_enabled:false});
  }catch{return reply(409,{error:'oauth_operation_unconfirmed',environment:'production'})}
 };
}
