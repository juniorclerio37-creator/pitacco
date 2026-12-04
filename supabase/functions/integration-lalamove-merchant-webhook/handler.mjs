// Service-only merchant receiver; no dispatch, no automatic registration,
// no modification of the legacy order or billing state.
import {openCredentials} from '../_shared/integration-credential-crypto.mjs';
import {lalamoveAccountFingerprint} from '../_shared/integration-lalamove-merchant.mjs';
import {lalamoveMerchantWebhookPath,verifyMerchantLalamoveWebhook} from '../_shared/integration-lalamove-webhook.mjs';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
async function bounded(req){
 const reader=req.body?.getReader();if(!reader)return new Uint8Array();
 const chunks=[];let n=0;
 try{while(true){const {done,value}=await reader.read();if(done)break;n+=value.length;if(n>65536){void reader.cancel().catch(()=>{});throw Error('body_too_large')}chunks.push(value)}
 const raw=new Uint8Array(n);let offset=0;for(const c of chunks){raw.set(c,offset);offset+=c.length}return raw
 }finally{reader.releaseLock()}
}
export function createLalamoveMerchantReceiver({load,record,resolveKey,now=Date.now}){
 return async function receive(req,{environment,receiverId}={}){
  const reply=status=>new Response(null,{status,headers:{'cache-control':'no-store','x-content-type-options':'nosniff'}});
  let path;try{path=lalamoveMerchantWebhookPath(environment,receiverId)}catch{return reply(404)}
  if(new URL(req.url).search)return reply(400);
  if(req.method!=='POST')return reply(405);
  let a,fields;
  try{
   a=await load({receiverId,environment});
   if(a?.receiver_id!==receiverId||a.environment!==environment||!uuid.test(a.store_id||'')||!Number.isSafeInteger(a.revision)||a.revision<1)return reply(503);
   fields=await openCredentials(a.envelope,{provider:'lalamove',environment,storeId:a.store_id,revision:a.revision},resolveKey);
   if(await lalamoveAccountFingerprint(fields.api_key,environment)!==a.account_fingerprint)return reply(503);
  }catch{return reply(503)}
  let raw;try{raw=await bounded(req)}catch{return reply(413)}
  // An empty registration probe is acknowledged only for a live grant.
  // It never marks events verified or creates an inbox record.
  if(raw.length===0){
   fields.api_key='';fields.api_secret='';
   return reply(environment==='sandbox'&&Number.isSafeInteger(a.handshake_until)&&a.handshake_until>=now()&&a.handshake_until<=now()+90000?200:400);
  }
  if(req.headers.get('content-type')?.split(';')[0].trim().toLowerCase()!=='application/json')return reply(415);
  let event;try{event=await verifyMerchantLalamoveWebhook(raw,{environment,receiverId,environmentVerified:true,apiKey:fields.api_key,apiSecret:fields.api_secret,now:now()})}catch(e){return reply(e.message==='invalid_signature'?401:400)}
  finally{fields.api_key='';fields.api_secret=''}
  try{
   const result=await record({p_receiver:receiverId,p_environment:environment,p_revision:a.revision,p_event_key:event.dedupeKey,p_order:event.providerOrderId,p_previous:event.previousOrderId,p_status:event.providerStatus,p_occurred:event.occurredAt});
   return reply(result?.recorded===true&&typeof result.duplicate==='boolean'?200:503);
  }catch{return reply(503)}
 };
}
