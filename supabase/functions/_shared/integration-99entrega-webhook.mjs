// 99Entrega webhook validation only. No order mutations or acknowledgement.
const encoder=new TextEncoder(),decoder=new TextDecoder('utf-8',{fatal:true});
const events=new Set(['DriverAccepted','DriverArrived','DriverBeginCharge','DriverCanceled','BroadcastTimeout','OrderCompleted','OrderClosed']);
const id=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{1,160}$/.test(v);
// The official normative text says base64; its Python example uses hex.
// Require a single explicitly configured encoding verified during homologation.
// Never auto-detect or silently fall back.
export async function verify99EntregaWebhook(raw,signature,secret,encoding){
 if(!(raw instanceof Uint8Array)||!raw.length||raw.length>65536||typeof secret!=='string'||!secret.length||secret.length>4096||typeof signature!=='string')return false;
 let bytes;
 try{
  if(encoding==='base64'&&/^[A-Za-z0-9+/]{43}=$/.test(signature)){
   bytes=Uint8Array.from(atob(signature),c=>c.charCodeAt(0));
   if(btoa(String.fromCharCode(...bytes))!==signature)return false;
  }else if(encoding==='hex'&&/^[0-9a-f]{64}$/.test(signature)){
   bytes=Uint8Array.from(signature.match(/../g),s=>parseInt(s,16));
  }else return false;
  if(bytes.length!==32)return false;
  const key=await crypto.subtle.importKey('raw',encoder.encode(secret),{name:'HMAC',hash:'SHA-256'},false,['verify']);
  return await crypto.subtle.verify('HMAC',key,bytes,raw);
 }catch{return false}
}
export async function parse99EntregaWebhook(raw,signature,secret,encoding,{now=Date.now(),maxAgeSeconds=86400}={}){
 if(!await verify99EntregaWebhook(raw,signature,secret,encoding))throw Error('invalid_signature');
 let event,message;
 try{event=JSON.parse(decoder.decode(raw));if(typeof event?.message!=='string')throw Error();message=JSON.parse(event.message)}catch{throw Error('invalid_payload')}
 if(!events.has(event?.event)||!id(event.event_id)||!Number.isSafeInteger(event.timestamp)||!Number.isFinite(now)||!Number.isSafeInteger(maxAgeSeconds)||maxAgeSeconds<1||event.timestamp>Math.floor(now/1000)+60||event.timestamp<Math.floor(now/1000)-maxAgeSeconds)throw Error('invalid_event');
 if(!message||typeof message!=='object'||Array.isArray(message))throw Error('invalid_message');
 if(event.event==='DriverCanceled'){
  if(!id(message.old_order_id)||!(message.new_order_id===''||id(message.new_order_id)))throw Error('invalid_message');
 }else if(!id(message.order_id))throw Error('invalid_message');
 if(message.external_order_id!==undefined&&!id(message.external_order_id))throw Error('invalid_message');
 return {event:event.event,eventId:event.event_id,timestamp:event.timestamp,orderId:event.event==='DriverCanceled'?message.old_order_id:message.order_id,newOrderId:event.event==='DriverCanceled'?(message.new_order_id||null):null,externalOrderId:message.external_order_id??null};
}
// Persist event ID atomically within the verified provider account and environment
// and reconcile order details before any state change. This parser is NOT a receiver.
