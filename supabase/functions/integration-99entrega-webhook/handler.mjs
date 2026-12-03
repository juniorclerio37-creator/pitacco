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
// Single sandbox account pilot. Configuration comes from trusted server-side provisioning,
// never from the event body, request query, or merchant-controlled headers.
export function create99EntregaWebhookReceiver({loadAccount,record,now=Date.now}){
 return async request=>{
  const reply=(status,body)=>Response.json(body,{status,headers:{'cache-control':'no-store','x-content-type-options':'nosniff'}});
  if(request.method!=='POST')return reply(405,{error:'method_not_allowed'});
  if(new URL(request.url).search)return reply(400,{error:'invalid_request'});
  if(request.headers.get('content-type')?.split(';')[0].trim().toLowerCase()!=='application/json')return reply(415,{error:'unsupported_content_type'});
  const signature=request.headers.get('x-webhook-signature');
  if(!signature)return reply(401,{error:'invalid_signature'});
  let account;
  try{account=await loadAccount()}catch{return reply(503,{error:'receiver_unavailable'})}
  if(!account||account.environment!=='sandbox'||account.enabled!==true||!uuid.test(account.id||'')||typeof account.secret!=='string'||!account.secret.length||!['base64','hex'].includes(account.encoding))return reply(503,{error:'receiver_unavailable'});
  let raw;
  try{raw=await readBounded(request)}catch(e){return reply(e.message==='too_large'?413:400,{error:'invalid_body'})}
  let event;
  try{event=await parse99EntregaWebhook(raw,signature,account.secret,account.encoding,{now:now()})}
  catch(e){return reply(e.message==='invalid_signature'?401:400,{error:e.message==='invalid_signature'?'invalid_signature':'invalid_event'})}
  try{
   const result=await record({p_account:account.id,p_event_id:event.eventId,p_event_type:event.event,p_timestamp:event.timestamp,p_order:event.orderId,p_replacement:event.newOrderId,p_external:event.externalOrderId});
   if(result?.recorded!==true||typeof result.duplicate!=='boolean'||!['pending_reconciliation','reconciled','attention'].includes(result.state))return reply(503,{error:'persistence_unconfirmed'});
   // HTTP 200 acknowledges durable receipt, not a business state transition.
   return reply(200,{received:true});
  }catch{return reply(503,{error:'persistence_unconfirmed'})}
 };
}
