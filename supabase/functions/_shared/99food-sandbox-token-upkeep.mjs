// Token upkeep for the explicitly enabled 99Food sandbox only.
// Uses the already validated get/refresh signature and shared token_gate lease.
// Never sends order actions; never logs credential material.
import {createHash,createCipheriv,createDecipheriv,hkdfSync,randomBytes} from 'node:crypto';
const fail=code=>{throw Error(code)};
const origin='https://openapi.99food.com';
const aad=(s,kind,extra='')=>Buffer.from(JSON.stringify(['99food','sandbox',s.storeId,s.appId,s.appShopId,s.revision,kind,extra]));
const exact=raw=>{JSON.parse(raw);return JSON.parse(raw.replace(/"(?:\\[\s\S]|[^"\\])*"|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?/g,x=>/^-?\d{16,}$/.test(x)?JSON.stringify(x):x))};
export async function renewSandboxToken({scope,enabled=false},deps){
 if(!enabled||scope?.environment!=='sandbox')return {status:'disabled'};
 const initial=await deps.inspect(scope);
 if(initial?.ready!==true)return {status:'blocked'};
 const now=deps.now??(()=>Math.floor(Date.now()/1000));
 if(Number(initial.expiration)>now()+180)return {status:'current'};
 const lease=await deps.reserve(scope);
 if(!lease?.acquired)return {status:'reserved'};
 let master,key,secretBytes,secret='';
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
  let result=await api('get');
  // Only the already observed expired-token response authorizes refresh.
  // If a still-valid token is returned, cache it and wait for the next cycle.
  if(result.errno===10102){
   const refreshed=await api('refresh');
   if(refreshed.errno!==0||refreshed.data!==true)fail('refresh_unconfirmed');
   await (deps.sleep??(ms=>new Promise(r=>setTimeout(r,ms))))(31000);
   result=await api('get');
  }
  if(result.errno!==0)fail('token_provider_rejected');
  const t=result.data,exp=t?.token_expiration_time;
  if(String(t?.app_id)!==scope.appId||t?.app_shop_id!==scope.appShopId||typeof t.auth_token!=='string'||!t.auth_token||Buffer.byteLength(t.auth_token)>4096||!Number.isSafeInteger(exp)||exp<=now())fail('token_scope_or_expiration');
  const iv=randomBytes(12),cipher=createCipheriv('aes-256-gcm',key,iv);cipher.setAAD(aad(scope,'auth-token',String(exp)));
  const sealed=Buffer.concat([iv,cipher.update(t.auth_token,'utf8'),cipher.final(),cipher.getAuthTag()]).toString('base64url');
  if(await deps.commit({scope,lease:lease.id,cipher:sealed,expiration:exp})!==true)fail('token_commit_unconfirmed');
  return {status:exp>now()+180?'renewed':'near_expiry',expiration:exp};
 }catch{return {status:'review'};}
 finally{secret='';master?.fill(0);key?.fill(0);secretBytes?.fill(0);}
}
