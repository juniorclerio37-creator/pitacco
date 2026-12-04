// Uber Direct status event verifier. Reference:
// https://developer.uber.com/docs/deliveries/guides/webhooks
// https://developer.uber.com/docs/deliveries/daas/references/api/webhooks/delivery-status-webhook
// Only a verified, account-bound test event becomes a reconciliation trigger.
// No webhook-only status changes, automatic dispatch or raw customer data storage.
const id=(v,prefix)=>typeof v==='string'&&v.startsWith(prefix)&&/^[A-Za-z0-9_-]{4,160}$/.test(v);
const customer=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{1,160}$/.test(v);
const statuses=new Set(['pending','pickup','pickup_complete','dropoff','delivered','canceled','returned']);
export async function verifyUberDirectTestWebhook(raw,{signature,signingKey,customerId,environment,environmentVerified,now=Date.now()}={}){
 if(environment!=='sandbox'||environmentVerified!==true||!customer(customerId)||typeof signingKey!=='string'||signingKey.length<16||signingKey.length>2048||!(raw instanceof Uint8Array)||raw.length===0||raw.length>65536||typeof signature!=='string'||!/^[0-9a-f]{64}$/i.test(signature)||!Number.isFinite(now))throw Error('invalid_webhook_context');
 const secret=await crypto.subtle.importKey('raw',new TextEncoder().encode(signingKey),{name:'HMAC',hash:'SHA-256'},false,['verify']);
 const bytes=Uint8Array.from(signature.match(/../g),h=>parseInt(h,16));
 if(!await crypto.subtle.verify('HMAC',secret,bytes,raw))throw Error('invalid_signature');
 let e;try{e=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(raw))}catch{throw Error('invalid_payload')}
 const t=typeof e?.created==='string'?Date.parse(e.created):NaN;
 if(e?.kind!=='event.delivery_status'||e.live_mode!==false||e.customer_id!==customerId||!id(e.id,'evt_')||!id(e.delivery_id,'del_')||!Number.isFinite(t)||t<now-86400000||t>now+60000||!statuses.has(e.status)||e.data?.id!==e.delivery_id||e.data.status!==e.status||e.data.live_mode!==false)throw Error('invalid_event');
 const batchId=id(e.batch_id,'bat_')?e.batch_id:null;
 if(batchId&&e.data.batch_id&&e.data.batch_id!==batchId)throw Error('invalid_event');
 return {provider:'uber-direct',environment:'sandbox',eventId:e.id,providerOrderId:e.delivery_id,eventType:e.kind,providerStatus:e.status,batchId,occurredAt:new Date(t).toISOString(),requiresReconciliation:true};
}
