import {parse99EntregaWebhook} from '../_shared/integration-99entrega-webhook.mjs';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
async function readBounded(request){
 const reader=request.body?.getReader();if(!reader)throw Error('invalid_body');
 let length=0;const chunks=[];
 try{
  while(true){const {done,value}=await reader.read();if(done)break;length+=value.length;if(length>65536)throw Error('too_large');chunks.push(value)}
  const raw=new Uint8Array(length);let offset=0;for(const chunk of chunks){raw.set(chunk,offset);offset+=chunk.length}return raw;
 }finally{await reader.cancel().catch(()=>{});reader.releaseLock()}
}
// A route identifies a preprovisioned receiver, never an identity from the payload.
export function receiverRoute(path){
 const prefix='/integration-99entrega-webhook';
 const p=path.startsWith('/functions/v1'+prefix)?path.slice(13):path;
 if(p==='/'||p===prefix||p===prefix+'/')return {id:null};
 const tail=p.startsWith(prefix+'/')?p.slice(prefix.length+1):p.startsWith('/')?p.slice(1):'';
 return /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(tail)?{id:tail}:null;
}
export function select99StoreReceiver(id,entries,globalSecret){
 if(!Array.isArray(entries)||!uuid.test(id||''))return null;
 const matches=entries.filter(e=>e?.id===id);
 if(matches.length!==1)return null;
 const a=matches[0];
 if(!uuid.test(a.storeId||'')||!Number.isSafeInteger(a.revision)||a.revision<1||typeof a.secret!=='string'||!a.secret.length||a.secret.length>4096||a.secret===globalSecret||!['base64','hex'].includes(a.encoding)||entries.some(e=>e!==a&&e?.secret===a.secret))return null;
 return {...a,environment:'sandbox',enabled:true};
}
export function create99EntregaWebhookReceiver({loadAccount,record,now=Date.now}){
 return async request=>{
  const reply=(status,body)=>Response.json(body,{status,headers:{'cache-control':'no-store','x-content-type-options':'nosniff'}});
  if(request.method!=='POST')return reply(405,{error:'method_not_allowed'});
  const url=new URL(request.url),route=receiverRoute(url.pathname);if(url.search||!route)return reply(400,{error:'invalid_request'});
  if(request.headers.get('content-type')?.split(';')[0].trim().toLowerCase()!=='application/json')return reply(415,{error:'unsupported_content_type'});
  const signature=request.headers.get('x-webhook-signature');
  if(!signature)return reply(401,{error:'invalid_signature'});
  let account;
  try{account=await loadAccount(route.id)}catch{return reply(503,{error:'receiver_unavailable'})}
  if(!account||account.environment!=='sandbox'||account.enabled!==true||!uuid.test(account.id||'')||typeof account.secret!=='string'||!account.secret.length||!['base64','hex'].includes(account.encoding))return reply(503,{error:'receiver_unavailable'});
  if(route.id!==null&&(account.id!==route.id||!uuid.test(account.storeId||'')||!Number.isSafeInteger(account.revision)||account.revision<1))return reply(503,{error:'receiver_unavailable'});
  if(route.id===null&&account.storeId!=null)return reply(503,{error:'receiver_unavailable'});
  let raw;
  try{raw=await readBounded(request)}catch(e){return reply(e.message==='too_large'?413:400,{error:'invalid_body'})}
  let event;
  try{event=await parse99EntregaWebhook(raw,signature,account.secret,account.encoding,{now:now()})}
  catch(e){return reply(e.message==='invalid_signature'?401:400,{error:e.message==='invalid_signature'?'invalid_signature':'invalid_event'})}
  try{
   const result=await record({p_account:account.id,p_event_id:event.eventId,p_event_type:event.event,p_timestamp:event.timestamp,p_order:event.orderId,p_replacement:event.newOrderId,p_external:event.externalOrderId},account);
   if(result?.recorded!==true||typeof result.duplicate!=='boolean'||!['pending_reconciliation','reconciled','attention'].includes(result.state))return reply(503,{error:'persistence_unconfirmed'});
   // HTTP 200 acknowledges durable receipt, not a business state transition.
   return reply(200,{received:true});
  }catch{return reply(503,{error:'persistence_unconfirmed'})}
 };
}
