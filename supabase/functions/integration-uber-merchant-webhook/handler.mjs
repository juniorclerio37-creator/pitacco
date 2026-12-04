import {openCredentials} from '../_shared/integration-credential-crypto.mjs';
import {uberClientFingerprint} from '../_shared/integration-uber-merchant-token.mjs';
import {verifyUberDirectTestWebhook} from '../_shared/integration-uber-direct-webhook.mjs';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
async function bounded(req){
 const reader=req.body?.getReader();if(!reader)throw Error('invalid_body');
 const chunks=[];let size=0;
 try{while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>65536){void reader.cancel().catch(()=>{});throw Error('body_too_large')}chunks.push(value)}
 const raw=new Uint8Array(size);let offset=0;for(const c of chunks){raw.set(c,offset);offset+=c.length}return raw
 }finally{reader.releaseLock()}
}
export function createUberMerchantReceiver({load,record,resolveKey,now=Date.now}){
 return async(req,{environment,receiverId}={})=>{
  const reply=status=>new Response(null,{status,headers:{'cache-control':'no-store','x-content-type-options':'nosniff'}});
  if(environment!=='sandbox'||!uuid.test(receiverId||'')||new URL(req.url).search)return reply(404);
  if(req.method!=='POST')return reply(405);
  if(req.headers.get('content-type')?.split(';')[0].trim().toLowerCase()!=='application/json')return reply(415);
  const primary=req.headers.get('x-uber-signature'),alternate=req.headers.get('x-postmates-signature');
  if(primary&&alternate&&primary.toLowerCase()!==alternate.toLowerCase()||!/^[0-9a-f]{64}$/i.test(primary||alternate||''))return reply(401);
  let raw;try{raw=await bounded(req)}catch{return reply(413)}
  let a,fields;
  try{
   a=await load({receiverId,environment});
   if(a?.receiver_id!==receiverId||a.environment!==environment||!uuid.test(a.store_id||'')||!uuid.test(a.customer_id||'')||!Number.isSafeInteger(a.revision)||a.revision<1)return reply(503);
   fields=await openCredentials(a.envelope,{provider:'uber-direct',environment,storeId:a.store_id,revision:a.revision},resolveKey);
   if(fields.customer_id!==a.customer_id||await uberClientFingerprint(fields.client_id)!==a.client_fingerprint)return reply(503);
  }catch{return reply(503)}
  let event;try{event=await verifyUberDirectTestWebhook(raw,{signature:primary||alternate,signingKey:fields.webhook_signing_key,customerId:a.customer_id,environment,environmentVerified:true,now:now()})}catch(e){return reply(e.message==='invalid_signature'?401:400)}
  finally{for(const k of Object.keys(fields))fields[k]=''}
  try{
   const r=await record({p_receiver:receiverId,p_environment:environment,p_revision:a.revision,p_customer:a.customer_id,p_event:event.eventId,p_delivery:event.providerOrderId,p_batch:event.batchId,p_status:event.providerStatus,p_occurred:event.occurredAt});
   return reply(r?.recorded===true&&typeof r.duplicate==='boolean'?200:503)
  }catch{return reply(503)}
 };
}
