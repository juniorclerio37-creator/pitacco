// Non-mutating authentication checks for the next global sandbox connectors.
import {getUberDirectTestToken} from './integration-partner-quotes.mjs';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const valid=(v,max)=>typeof v==='string'&&v.length>0&&v.length<=max&&!/\s/.test(v);
export function validatePartnerCredentialFields(provider,fields){
 if(!fields||Object.getPrototypeOf(fields)!==Object.prototype)return false;
 if(provider==='ifood-shipping')return Object.keys(fields).length===2&&uuid.test(fields.client_id||'')&&valid(fields.client_secret,2048);
 if(provider==='uber-direct')return Object.keys(fields).length===3&&uuid.test(fields.customer_id||'')&&valid(fields.client_id,512)&&valid(fields.client_secret,2048);
 if(provider==='lalamove')return Object.keys(fields).length===2&&valid(fields.api_key,512)&&fields.api_key.startsWith('pk_test')&&valid(fields.api_secret,2048)&&fields.api_secret.startsWith('sk_test');
 return false;
}
export async function probePartnerSandbox(provider,fields,{fetcher=fetch,now=Date.now}={}){
 if(!validatePartnerCredentialFields(provider,fields))throw Error('invalid_credentials');
 if(provider==='ifood-shipping'){
  const r=await fetcher('https://merchant-api.ifood.com.br/authentication/v1.0/oauth/token',{method:'POST',body:new URLSearchParams({grantType:'client_credentials',clientId:fields.client_id,clientSecret:fields.client_secret}),redirect:'error',signal:AbortSignal.timeout(8000)});
  if(!r.ok)throw Error('authentication_rejected');
  const d=await r.json();
  if(typeof d.accessToken!=='string'||!d.accessToken||!Number.isFinite(Number(d.expiresIn))||Number(d.expiresIn)<=0)throw Error('invalid_response');
  return {authenticated:true,environment_verified:false,account_verified:false,homologated:false,client_id:fields.client_id,expires_at:new Date(now()+Number(d.expiresIn)*1000).toISOString()};
 }
 if(provider==='uber-direct'){
  const r=await getUberDirectTestToken({environment:'sandbox',environmentVerified:true,testFixture:true,externalOrderId:'credential-probe',customerId:fields.customer_id,clientId:fields.client_id,clientSecret:fields.client_secret},{fetcher,now});
  // OAuth verifies application credentials, not customer ID ownership or environment.
  return {authenticated:true,environment_verified:false,account_verified:false,homologated:false,expires_at:new Date(r.expiresAt).toISOString()};
 }
 const t=now(),path='/v3/cities',enc=new TextEncoder();
 const key=await crypto.subtle.importKey('raw',enc.encode(fields.api_secret),{name:'HMAC',hash:'SHA-256'},false,['sign']);
 const digest=await crypto.subtle.sign('HMAC',key,enc.encode(t+'\r\nGET\r\n'+path+'\r\n\r\n'));
 const signature=[...new Uint8Array(digest)].map(b=>b.toString(16).padStart(2,'0')).join('');
 const r=await fetcher('https://rest.sandbox.lalamove.com'+path,{method:'GET',headers:{Authorization:'hmac '+fields.api_key+':'+t+':'+signature,Market:'BR','Request-ID':crypto.randomUUID(),Accept:'application/json'},redirect:'error',signal:AbortSignal.timeout(8000)});
 if(!r.ok)throw Error('authentication_rejected');
 const body=await r.json();
 if(!Array.isArray(body?.data)||body.data.length>500||!body.data.every(c=>typeof c.locode==='string'&&typeof c.name==='string'&&Array.isArray(c.services)))throw Error('invalid_response');
 return {authenticated:true,environment_verified:true,account_verified:false,homologated:false,city_count:body.data.length};
}
