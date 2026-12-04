// Uber Direct BYOK: server-side OAuth cache with durable, tenant-scoped refresh leases.
// No token is returned to merchant clients. No dispatch or implicit mutation retry.
import {sealCredentials,openCredentials} from './integration-credential-crypto.mjs';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const safe=(v,max)=>typeof v==='string'&&v.length>0&&v.length<=max&&!/\s|[\u0000-\u001f\u007f]/.test(v);
const enc=new TextEncoder();
export async function uberClientFingerprint(clientId){
 if(!safe(clientId,512))throw Error('invalid_credentials');
 return [...new Uint8Array(await crypto.subtle.digest('SHA-256',enc.encode('uber-direct:'+clientId)))].map(x=>x.toString(16).padStart(2,'0')).join('');
}
async function scope(c){
 if(c?.provider!=='uber-direct'||!uuid.test(c.storeId||'')||!['sandbox','production'].includes(c.environment)||!Number.isSafeInteger(c.revision)||c.revision<1||c.authorized!==true||!uuid.test(c.fields?.customer_id||'')||!safe(c.fields?.client_id,512)||!safe(c.fields?.client_secret,2048))throw Error('credential_context_unavailable');
 return {provider:c.provider,environment:c.environment,storeId:c.storeId,revision:c.revision,clientFingerprint:await uberClientFingerprint(c.fields.client_id)};
}
const same=(a,b)=>a.provider===b.provider&&a.environment===b.environment&&a.storeId===b.storeId&&a.revision===b.revision&&a.clientFingerprint===b.clientFingerprint;
export async function requestUberMerchantToken(fields,{fetcher=fetch,now=Date.now}={}){
 if(!safe(fields?.client_id,512)||!safe(fields?.client_secret,2048))throw Error('invalid_credentials');
 const started=now();
 let r;try{r=await fetcher('https://auth.uber.com/oauth/v2/token',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body:new URLSearchParams({client_id:fields.client_id,client_secret:fields.client_secret,grant_type:'client_credentials',scope:'eats.deliveries'}).toString(),redirect:'error',signal:AbortSignal.timeout(8000)})}catch{throw Error('authentication_unavailable')}
 if(!r.ok)throw Error(r.status===429?'authentication_rate_limited':r.status===401||r.status===403?'authentication_rejected':'authentication_unavailable');
 let d;try{d=await r.json()}catch{throw Error('invalid_token_response')}
 if(!safe(d?.access_token,8192)||String(d.token_type).toLowerCase()!=='bearer'||!String(d.scope||'').split(/\s+/).includes('eats.deliveries')||!Number.isSafeInteger(d.expires_in)||d.expires_in<1||d.expires_in>2678400)throw Error('invalid_token_response');
 const expiresAt=started+d.expires_in*1000;
 if(expiresAt<=now())throw Error('token_expired');
 return {accessToken:d.access_token,expiresAt};
}
export function createUberMerchantTokenManager({loadCurrent,cache,keyId,masterKey,fetcher=fetch,now=Date.now}){
 if(typeof loadCurrent!=='function'||!cache||!['claim','complete','invalidate'].every(k=>typeof cache[k]==='function')||!(masterKey instanceof Uint8Array)||masterKey.length!==32||!safe(keyId,64))throw Error('invalid_token_manager');
 async function get(){
  const c=await loadCurrent(),s=await scope(c);
  const claim=await cache.claim(s);
  if(!claim||!['cached','refresh','busy','cooldown'].includes(claim.state))throw Error('token_cache_unavailable');
  if(claim.state==='busy'||claim.state==='cooldown')throw Error('token_refresh_'+claim.state);
  if(claim.state==='cached'){
   if(!uuid.test(claim.token_id||'')||claim.envelope?.key_id!==keyId||!Number.isSafeInteger(claim.expires_at)||claim.expires_at<=now())throw Error('invalid_cached_token');
   const d=await openCredentials(claim.envelope,s,async()=>masterKey);
   if(d.token_kind!=='uber_direct_oauth_v1'||d.token_id!==claim.token_id||d.expires_at!==String(claim.expires_at)||!safe(d.access_token,8192))throw Error('invalid_cached_token');
   if(!same(s,await scope(await loadCurrent())))throw Error('credential_changed');
   return {accessToken:d.access_token,expiresAt:claim.expires_at,tokenId:claim.token_id,scope:s};
  }
  if(!uuid.test(claim.lease_id||''))throw Error('invalid_token_lease');
  let committed=false;
  try{
   const t=await requestUberMerchantToken(c.fields,{fetcher,now});
   if(!same(s,await scope(await loadCurrent())))throw Error('credential_changed');
   const envelope=await sealCredentials({token_kind:'uber_direct_oauth_v1',token_id:claim.lease_id,expires_at:String(t.expiresAt),access_token:t.accessToken},s,keyId,masterKey);
   const result=await cache.complete(s,claim.lease_id,{envelope,expiresAt:t.expiresAt});
   if(result?.committed!==true)throw Error('token_commit_unconfirmed');
   committed=true;
   if(!same(s,await scope(await loadCurrent())))throw Error('credential_changed');
   return {...t,tokenId:claim.lease_id,scope:s};
  }finally{if(!committed)try{await cache.complete(s,claim.lease_id,null)}catch{/* lease expires; cooldown persists */}}
 }
 async function invalidate(t){
  const s=await scope(await loadCurrent());
  if(!t||!uuid.test(t.tokenId||'')||!t.scope||!same(s,t.scope))return false;
  return (await cache.invalidate(s,t.tokenId))?.invalidated===true;
 }
 return {get,invalidate};
}
// The injected RPC function uses the server's service role only, never browser auth.
export function uberPostgresTokenCache(rpc){
 const params=s=>({p_store:s.storeId,p_environment:s.environment,p_revision:s.revision,p_client_fingerprint:s.clientFingerprint});
 return {
  claim:s=>rpc('pitacco_uber_token_claim',params(s)),
  complete:(s,lease,t)=>rpc('pitacco_uber_token_complete',{...params(s),p_lease:lease,p_expires_ms:t?.expiresAt??null,p_key_id:t?.envelope.key_id??null,p_iv:t?.envelope.iv??null,p_ciphertext:t?.envelope.ciphertext??null}),
  invalidate:(s,id)=>rpc('pitacco_uber_token_invalidate',{...params(s),p_token:id})
 };
}
