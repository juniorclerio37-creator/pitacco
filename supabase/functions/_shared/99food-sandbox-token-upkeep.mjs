// Token upkeep for the explicitly enabled 99Food sandbox only.
// Uses the already validated get/refresh signature and shared token_gate lease.
// Never sends order actions; never logs credential material.
import {createHash,createCipheriv,createDecipheriv,hkdfSync,randomBytes} from 'node:crypto';
const fail=code=>{throw Error(code)};
export const RENEWAL_MARGIN_SECONDS=600;
export const REFRESH_SETTLE_MS=125000;
const origin='https://openapi.99food.com';
const aad=(s,kind,extra='')=>Buffer.from(JSON.stringify(['99food','sandbox',s.storeId,s.appId,s.appShopId,s.revision,kind,extra]));
const exact=raw=>{JSON.parse(raw);return JSON.parse(raw.replace(/"(?:\\[\s\S]|[^"\\])*"|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?/g,x=>/^-?\d{16,}$/.test(x)?JSON.stringify(x):x))};
export async function renewSandboxToken({scope,enabled=false},deps){
 if(!enabled||scope?.environment!=='sandbox')return {status:'disabled'};
 const initial=await deps.inspect(scope);
 if(initial?.ready!==true)return {status:'blocked'};
 const now=deps.now??(()=>Math.floor(Date.now()/1000));
 if(Number(initial.expiration)>=now()+RENEWAL_MARGIN_SECONDS)return {status:'current'};
 const lease=await deps.reserve(scope);
 if(!lease?.acquired)return {status:'reserved'};
 let master,key,secretBytes,secret='',overlapExpiration=null;
 const closeOverlap=async()=>{
  if(overlapExpiration===null)return;
  try{if(await deps.closeOverlap?.({scope,lease:lease.id,expiration:overlapExpiration})===true)overlapExpiration=null;}catch{/* keep auth reservation; never retry provider POST */}
 };
 try{
  const raw=await deps.getMasterKey();
  master=Buffer.from(raw,'base64');if(master.length!==32||master.toString('base64')!==raw)fail('invalid_master_key');
  key=Buffer.from(hkdfSync('sha256',master,'pitacco-99food-v1','sandbox-credential-v1',32));
  const b=Buffer.from(lease.secretCipher,'base64url');if(b.length<29)fail('invalid_cipher');
  const d=createDecipheriv('aes-256-gcm',key,b.subarray(0,12));d.setAAD(aad(scope,'app-secret'));d.setAuthTag(b.subarray(-16));
  secretBytes=Buffer.concat([d.update(b.subarray(12,-16)),d.final()]);secret=secretBytes.toString('utf8');
  if(!secret||/^[*•●]+$/u.test(secret)||/[\s\x00-\x1f\x7f]/.test(secret))fail('invalid_secret');
  const api=async action=>{
   const p={app_id:scope.appId,app_secret:secret,app_shop_id:scope.appShopId,timestamp:String(now())};
   p.sign=createHash('md5').update(Object.keys(p).sort().map(k=>k+'='+p[k]).join('&')+secret,'utf8').digest('hex');
   const url=new URL('/v1/auth/authtoken/'+action,origin);url.search=new URLSearchParams(p);
   const r=await (deps.fetchImpl??fetch)(url,{method:'GET',redirect:'error',cache:'no-store',signal:AbortSignal.timeout(8000)});
   if(!r.ok)fail('token_provider_http');
   let size=0;const chunks=[];for await(const chunk of r.body){size+=chunk.length;if(size>1048576)fail('token_response_limit');chunks.push(chunk)}
   const result=exact(new TextDecoder('utf-8',{fatal:true}).decode(Buffer.concat(chunks)));
   if(!Number.isSafeInteger(result?.errno))fail('token_provider_response');
   return result;
  };
  const validate=result=>{
   const t=result.data,exp=t?.token_expiration_time;
   if(result.errno!==0||String(t?.app_id)!==scope.appId||t?.app_shop_id!==scope.appShopId||typeof t.auth_token!=='string'||!t.auth_token||Buffer.byteLength(t.auth_token)>4096||!Number.isSafeInteger(exp)||exp<=now())fail('token_scope_or_expiration');
   return t;
  };
  const seal=t=>{
   const exp=t.token_expiration_time,iv=randomBytes(12),cipher=createCipheriv('aes-256-gcm',key,iv);
   cipher.setAAD(aad(scope,'auth-token',String(exp)));
   return Buffer.concat([iv,cipher.update(t.auth_token,'utf8'),cipher.final(),cipher.getAuthTag()]).toString('base64url');
  };
  const first=await api('get');
  let t;
  if(first.errno===0)t=validate(first);
  else if(first.errno!==10102)fail('token_provider_rejected');
  const cachedExpiration=Number(initial.expiration);
  if(t&&t.token_expiration_time<cachedExpiration)fail('token_expiration_regressed');
  // Reuse a newer valid token found by GET; do not repeat refresh after a
  // completed but previously unobserved issuance.
  if(!t||(t.token_expiration_time<now()+RENEWAL_MARGIN_SECONDS&&t.token_expiration_time<=cachedExpiration)){
   const previousExp=Math.max(cachedExpiration,t?.token_expiration_time??0);
   const old=t;
   // Observations are read-only. A routine renewal must still succeed
   // when a completed-order probe is unavailable; strict manual probes
   // retain their baseline requirement.
   let probeEnabled=typeof deps.observeOldToken==='function';
   const observe=async stage=>{
    if(!probeEnabled)return true;
    if(!old)return false;
    try{return await deps.observeOldToken({stage,token:old.auth_token,expiration:old.token_expiration_time})===true;}
    catch{return false;}
   };
   const parallel=typeof deps.publishUsableOld==='function'&&typeof deps.closeOverlap==='function';
   if(!await observe('before_refresh')){
    if(deps.requireOverlapBaseline!==false)fail('overlap_baseline_unconfirmed');
    // An optional baseline transport failure must not suppress all later
    // observations in the independent renewal path.
    if(!parallel)probeEnabled=false;
   }
   const refreshed=await api('refresh');
   if(refreshed.errno!==0||refreshed.data!==true)fail('refresh_unconfirmed');
   const canOverlap=()=>probeEnabled&&parallel&&old
    &&old.token_expiration_time===cachedExpiration&&old.token_expiration_time>=now()+300;
   // Keep the auth rate-limit lease. Only an affirmative official read
   // after refresh permits the exact old cache for this lease.
   const openOverlap=async accepted=>{
    if(!accepted||!canOverlap()||overlapExpiration!==null)return false;
    overlapExpiration=old.token_expiration_time;
    try{
     if(await deps.publishUsableOld({scope,lease:lease.id,cipher:seal(old),expiration:overlapExpiration})===true)return true;
    }catch{/* ambiguous commit: revoke this exact proof before another attempt */}
    await closeOverlap();
    return false;
   };
   let usable=await openOverlap(await observe('refresh_accepted'));
   const sleep=deps.sleep??(ms=>new Promise(r=>setTimeout(r,ms)));
   // Recover from a transient read or cache failure early, without repeating
   // refresh, shortening the provider propagation wait, or releasing leases.
   // Three bounded read-only retries, only while the old cache is eligible.
   let remaining=REFRESH_SETTLE_MS;
   for(let retry=0;!usable&&canOverlap()&&overlapExpiration===null&&retry<3;retry++){
    await sleep(10000);remaining-=10000;
    usable=await openOverlap(await observe('refresh_accepted'));
   }
   await sleep(remaining);
   if(!await observe('before_new_token_read'))await closeOverlap();
   t=undefined;
   for(let i=0;i<2;i++){
    const result=await api('get');
    if(result.errno===0){
     const candidate=validate(result);
     if(candidate.token_expiration_time>previousExp){t=candidate;break;}
    }else if(result.errno!==10102)fail('token_provider_rejected');
    if(i===0)await sleep(31000);
   }
   if(!t)fail('new_token_not_confirmed');
   if(!await observe('new_token_observed'))await closeOverlap();
  }
  const exp=t.token_expiration_time;
  const sealed=seal(t);
  if(await deps.commit({scope,lease:lease.id,cipher:sealed,expiration:exp})!==true)fail('token_commit_unconfirmed');
  overlapExpiration=null;
  return {status:exp>=now()+RENEWAL_MARGIN_SECONDS?'renewed':'near_expiry',expiration:exp};
 }catch{await closeOverlap();return {status:'review'};}
 finally{secret='';master?.fill(0);key?.fill(0);secretBytes?.fill(0);}
}
