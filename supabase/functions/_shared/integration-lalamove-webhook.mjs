// Lalamove V3 incoming webhook verification. Reference:
// https://developers.lalamove.com/files/v3_Webhook_v1.5.pdf (pp. 7-8, 15, 22, 31).
// Signature covers timestamp, POST, receiver path and JSON.stringify(data),
// NOT the outer eventId/eventType. Never use envelope fields to authorize operations.
export const LALAMOVE_SANDBOX_PATH='/api/integrations/webhooks/lalamove/sandbox';
const orderId=v=>typeof v==='string'&&/^\d{1,30}$/.test(v);
const states=new Set(['ASSIGNING_DRIVER','ON_GOING','PICKED_UP','COMPLETED','CANCELED','REJECTED','EXPIRED']);
const hex=b=>[...new Uint8Array(b)].map(x=>x.toString(16).padStart(2,'0')).join('');
const enc=new TextEncoder();
const receiverIdPattern=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
export function lalamoveMerchantWebhookPath(environment,receiverId){
 if(!['sandbox','production'].includes(environment)||!receiverIdPattern.test(receiverId||''))throw Error('invalid_receiver');
 return '/api/integrations/webhooks/lalamove/'+environment+'/'+receiverId;
}
export async function verifyLalamoveTestWebhook(raw,context={}){
 if(context.environment!=='sandbox')throw Error('invalid_context');
 return verifyLalamoveWebhook(raw,{...context,path:LALAMOVE_SANDBOX_PATH});
}
export async function verifyMerchantLalamoveWebhook(raw,context={}){
 return verifyLalamoveWebhook(raw,{...context,path:lalamoveMerchantWebhookPath(context.environment,context.receiverId)});
}
async function verifyLalamoveWebhook(raw,{apiKey,apiSecret,environment,environmentVerified,path,now=Date.now()}={}){
 const prefix=environment==='sandbox'?'test':environment==='production'?'prod':null;
 if(!prefix||environmentVerified!==true||typeof apiKey!=='string'||!apiKey.startsWith('pk_'+prefix)||apiKey.length>512||typeof apiSecret!=='string'||!apiSecret.startsWith('sk_'+prefix)||apiSecret.length>2048||!(raw instanceof Uint8Array)||raw.length===0||raw.length>65536||!Number.isFinite(now))throw Error('invalid_context');
 let e;try{e=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(raw))}catch{throw Error('invalid_payload')}
 if(!e||e.apiKey!==apiKey||e.eventVersion!=='v3'||!Number.isSafeInteger(e.timestamp)||typeof e.signature!=='string'||!/^[0-9a-f]{64}$/i.test(e.signature)||!e.data||typeof e.data!=='object'||Array.isArray(e.data))throw Error('invalid_event');
 // Incoming webhook timestamp is seconds; outgoing authentication is milliseconds.
 const t=e.timestamp*1000;
 if(!Number.isSafeInteger(t)||t<now-86400000||t>now+60000)throw Error('invalid_event');
 const body=JSON.stringify(e.data);
 const signed=enc.encode(e.timestamp+'\r\nPOST\r\n'+path+'\r\n\r\n'+body);
 const key=await crypto.subtle.importKey('raw',enc.encode(apiSecret),{name:'HMAC',hash:'SHA-256'},false,['verify']);
 const sig=Uint8Array.from(e.signature.match(/../g),x=>parseInt(x,16));
 if(!await crypto.subtle.verify('HMAC',key,sig,signed))throw Error('invalid_signature');
 const d=e.data,order=d.order,updated=typeof d.updatedAt==='string'?Date.parse(d.updatedAt):NaN;
 if(!orderId(order?.orderId)||!Number.isFinite(updated)||updated>t+60000||updated<now-86400000)throw Error('invalid_event');
 if(order.market!==undefined&&(typeof order.market!=='string'||!/^BR(?:[_ ][A-Z0-9]{2,8})?$/.test(order.market)))throw Error('invalid_market');
 if(d.prevOrderId!==undefined&&(!orderId(d.prevOrderId)||d.prevOrderId===order.orderId))throw Error('invalid_replacement');
 // Only signed data determines normalized references. Replays with different
 // eventId/eventType or timestamp yield the same digest; account scopes it in storage.
 const dedupeKey=hex(await crypto.subtle.digest('SHA-256',enc.encode(body)));
 return {provider:'lalamove',environment,dedupeKey,providerOrderId:order.orderId,previousOrderId:d.prevOrderId??null,providerStatus:states.has(order.status)?order.status:null,occurredAt:new Date(updated).toISOString(),requiresReconciliation:true};
}
// Register only the fixed test receiver after the trusted server confirms the
// account, credential revision and actual receiver readiness. Never called on save.
export async function registerLalamoveTestWebhook(c,{fetcher=fetch,now=Date.now}={}){
 const url='https://pitacco.com.br'+LALAMOVE_SANDBOX_PATH;
 if(c?.environment!=='sandbox'||c.environmentVerified!==true||c.accountVerified!==true||c.ownerAuthorized!==true||c.receiverReady!==true||c.receiverUrl!==url||!Number.isSafeInteger(c.credentialRevision)||c.credentialRevision<1||c.receiverCredentialRevision!==c.credentialRevision||typeof c.apiKey!=='string'||!c.apiKey.startsWith('pk_test')||typeof c.apiSecret!=='string'||!c.apiSecret.startsWith('sk_test'))throw Error('unverified_context');
 const path='/v3/webhook',body=JSON.stringify({data:{url}}),time=now();
 const key=await crypto.subtle.importKey('raw',enc.encode(c.apiSecret),{name:'HMAC',hash:'SHA-256'},false,['sign']);
 const signature=hex(await crypto.subtle.sign('HMAC',key,enc.encode(time+'\r\nPATCH\r\n'+path+'\r\n\r\n'+body)));
 let r;try{r=await fetcher('https://rest.sandbox.lalamove.com'+path,{method:'PATCH',headers:{Authorization:'hmac '+c.apiKey+':'+time+':'+signature,Market:'BR','Request-ID':crypto.randomUUID(),'Content-Type':'application/json'},body,redirect:'error',signal:AbortSignal.timeout(8000)})}catch{throw Error('registration_unconfirmed')}
 if(!r.ok)throw Error('registration_unconfirmed');
 let result;try{result=await r.json()}catch{throw Error('registration_unconfirmed')}
 if(result?.data?.url!==url)throw Error('registration_unconfirmed');
 return {provider:'lalamove',environment:'sandbox',registered:true,eventsVerified:false,homologated:false,credentialRevision:c.credentialRevision};
}
