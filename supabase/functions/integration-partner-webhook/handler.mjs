import {verifyUberDirectTestWebhook} from '../_shared/integration-uber-direct-webhook.mjs';
import {verifyLalamoveTestWebhook} from '../_shared/integration-lalamove-webhook.mjs';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
async function bounded(request){
 const reader=request.body?.getReader();if(!reader)return new Uint8Array();
 const chunks=[];let size=0;
 try{while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>65536)throw Error('too_large');chunks.push(value)}const bytes=new Uint8Array(size);let offset=0;for(const c of chunks){bytes.set(c,offset);offset+=c.length}return bytes}
 finally{await reader.cancel().catch(()=>{});reader.releaseLock()}
}
// Sandbox receiver for one server-provisioned account per provider.
// No body-supplied account selection or credentials; no order mutation.
export function createPartnerWebhookReceiver({provider,loadAccount,record,now=Date.now}){
 if(!['uber-direct','lalamove'].includes(provider))throw Error('unsupported_provider');
 return async request=>{
  const reply=(status,body)=>Response.json(body,{status,headers:{'cache-control':'no-store','x-content-type-options':'nosniff'}});
  if(request.method!=='POST')return reply(405,{error:'method_not_allowed'});
  if(new URL(request.url).search)return reply(400,{error:'invalid_request'});
  let a;try{a=await loadAccount()}catch{return reply(503,{error:'receiver_unavailable'})}
  if(a?.provider!==provider||a.environment!=='sandbox'||a.environmentVerified!==true||a.enabled!==true||!uuid.test(a.id||'')||!Number.isSafeInteger(a.credentialRevision)||a.credentialRevision<1)return reply(503,{error:'receiver_unavailable'});
  let raw;try{raw=await bounded(request)}catch{return reply(413,{error:'invalid_body'})}
  // Empty Lalamove registration probes carry no business event. Only a
  // time-limited trusted enrollment flow may acknowledge one; never store it.
  if(raw.length===0&&provider==='lalamove'&&Number.isFinite(a.handshakeUntil)&&a.handshakeUntil>=now()&&a.handshakeUntil<=now()+120000)return new Response(null,{status:200,headers:{'cache-control':'no-store'}});
  if(request.headers.get('content-type')?.split(';')[0].trim().toLowerCase()!=='application/json')return reply(415,{error:'unsupported_content_type'});
  let e;
  try{
   if(provider==='uber-direct'){
    const primary=request.headers.get('x-uber-signature'),alternate=request.headers.get('x-postmates-signature');
    if(primary&&alternate&&primary.toLowerCase()!==alternate.toLowerCase())return reply(401,{error:'invalid_signature'});
    e=await verifyUberDirectTestWebhook(raw,{signature:primary||alternate,signingKey:a.signingKey,customerId:a.customerId,environment:a.environment,environmentVerified:true,now:now()});
   }else e=await verifyLalamoveTestWebhook(raw,{apiKey:a.apiKey,apiSecret:a.apiSecret,environment:a.environment,environmentVerified:true,now:now()});
  }catch(error){return reply(error.message==='invalid_signature'?401:400,{error:'invalid_event'})}
  try{
   const result=await record({p_account:a.id,p_provider:provider,p_revision:a.credentialRevision,p_event_key:e.eventId||e.dedupeKey,p_order:e.providerOrderId,p_previous:e.previousOrderId??null,p_batch:e.batchId??null,p_status:e.providerStatus??null,p_occurred:e.occurredAt});
   if(result?.recorded!==true||typeof result.duplicate!=='boolean'||!['pending_reconciliation','reconciled','attention'].includes(result.state))return reply(503,{error:'persistence_unconfirmed'});
   return new Response(null,{status:200,headers:{'cache-control':'no-store'}});
  }catch{return reply(503,{error:'persistence_unconfirmed'})}
 };
}
