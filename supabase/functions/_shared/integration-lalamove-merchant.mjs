// Merchant-owned Lalamove credentials. All calls must be server-side.
const origins={sandbox:'https://rest.sandbox.lalamove.com',production:'https://rest.lalamove.com'};
const enc=new TextEncoder();
const orderId=v=>typeof v==='string'&&/^\d{1,19}$/.test(v);
export function validLalamoveCredentials(fields,environment){
 const prefix=environment==='sandbox'?'test':environment==='production'?'prod':null;
 return !!prefix&&fields&&Object.getPrototypeOf(fields)===Object.prototype&&Object.keys(fields).length===2&&['api_key','api_secret'].every(k=>typeof fields[k]==='string'&&fields[k].length<=2048&&/^[A-Za-z0-9_-]+$/.test(fields[k]))&&fields.api_key.startsWith('pk_'+prefix+'_')&&fields.api_secret.startsWith('sk_'+prefix+'_');
}
export async function lalamoveAccountFingerprint(apiKey,environment){
 // Public-key identifier is hashed for duplicate-account detection; not a secret.
 if(typeof apiKey!=='string'||!Object.hasOwn(origins,environment))throw Error('invalid_credentials');
 return [...new Uint8Array(await crypto.subtle.digest('SHA-256',enc.encode('lalamove:'+environment+':'+apiKey)))].map(x=>x.toString(16).padStart(2,'0')).join('');
}
export async function lalamoveSignedRequest(fields,environment,method,path,payload,{fetcher=fetch,now=Date.now}={}){
 if(!validLalamoveCredentials(fields,environment)||!['GET','POST','DELETE','PATCH'].includes(method)||!/^\/v3\/(cities|quotations|orders|webhook)(?:\/[A-Za-z0-9_-]{1,160}){0,3}$/.test(path))throw Error('invalid_request');
 if(!['GET','DELETE'].includes(method)&&!payload)throw Error('invalid_request');
 const body=payload?JSON.stringify(payload):'',time=now();
 if(!Number.isSafeInteger(time)||body.length>65536)throw Error('invalid_request');
 const key=await crypto.subtle.importKey('raw',enc.encode(fields.api_secret),{name:'HMAC',hash:'SHA-256'},false,['sign']);
 const sig=[...new Uint8Array(await crypto.subtle.sign('HMAC',key,enc.encode(time+'\r\n'+method+'\r\n'+path+'\r\n\r\n'+body)))].map(b=>b.toString(16).padStart(2,'0')).join('');
 return fetcher(origins[environment]+path,{method,headers:{Authorization:'hmac '+fields.api_key+':'+time+':'+sig,Market:'BR','Request-ID':crypto.randomUUID(),...(body?{'Content-Type':'application/json'}:{})},...(body?{body}:{}),redirect:'error',signal:AbortSignal.timeout(8000)});
}
// Read-only authentication probe, no quote, order, wallet charge or webhook overwrite.
export async function probeMerchantLalamove(fields,environment,opts={}){
 const r=await lalamoveSignedRequest(fields,environment,'GET','/v3/cities',null,opts);
 if(!r.ok)throw Error('authentication_rejected');
 const d=await r.json();
 if(!Array.isArray(d?.data)||d.data.length>500||!d.data.every(x=>typeof x.locode==='string'&&typeof x.name==='string'&&Array.isArray(x.services)))throw Error('invalid_response');
 const cities=d.data.filter(x=>/^BR(?: |_)\w+$/.test(x.locode)).map(x=>({locode:x.locode,name:x.name,serviceTypes:[...new Set(x.services.filter(s=>typeof s?.key==='string'&&/^[A-Z0-9_]{1,80}$/.test(s.key)).map(s=>s.key))]}));
 return {authenticated:true,environment,accountFingerprint:await lalamoveAccountFingerprint(fields.api_key,environment),cities,webhookVerified:false,dispatchEnabled:false};
}
// A verified, persisted server-side authorization is required before any write.
// Cancellation request never implies cancellation of the Pitacco customer order.
export async function cancelMerchantLalamoveTest(c,{fetcher=fetch,now=Date.now}={}){
 if(c?.environment!=='sandbox'||c.environmentVerified!==true||c.bindingVerified!==true||c.authorized!==true||c.custody!=='store'||!orderId(c.providerOrderId)||!Number.isSafeInteger(c.credentialRevision)||c.credentialRevision<1)throw Error('unverified_context');
 try{
  const r=await lalamoveSignedRequest(c.fields,c.environment,'DELETE','/v3/orders/'+c.providerOrderId,null,{fetcher,now});
  return {state:r.status===204?'cancellation_requested':r.status===409?'cancellation_rejected':'uncertain',requiresReconciliation:true,allowNewDispatch:false};
 }catch{return {state:'uncertain',requiresReconciliation:true,allowNewDispatch:false}}
}
