import {merchantFirebaseMessage} from './message.mjs';
const tokenEndpoint='https://oauth2.googleapis.com/token';
const encoder=new TextEncoder();
const encode=bytes=>btoa(String.fromCharCode(...bytes)).replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'');
const segment=value=>encode(encoder.encode(JSON.stringify(value)));
const response=(value,status=200)=>Response.json(value,{status,headers:{'cache-control':'no-store'}});
export function createMerchantOrderPush({url,serviceKey,account,loadAccount,expectedProject,cronSecret,verifyCron,fetcher=fetch,now=()=>Date.now(),getAccessToken}){
 let cache;
 async function rpc(name,body={}){
  const res=await fetcher(new URL('/rest/v1/rpc/'+name,url),{method:'POST',redirect:'error',signal:AbortSignal.timeout(5500),headers:{apikey:serviceKey,authorization:'Bearer '+serviceKey,'content-type':'application/json'},body:JSON.stringify(body)});
  if(!res.ok)throw Error('database');
  return res.status===204?null:res.json();
 }
 async function oauth(account){
  if(getAccessToken)return getAccessToken();
  if(cache&&cache.expires>now()&&cache.account===account.private_key&&cache.email===account.client_email)return cache.token;
  const sec=Math.floor(now()/1000);
  const input=segment({alg:'RS256',typ:'JWT'})+'.'+segment({iss:account.client_email,scope:'https://www.googleapis.com/auth/firebase.messaging',aud:tokenEndpoint,iat:sec,exp:sec+3600});
  const pem=account.private_key.replace(/-----[^-]+-----|\s+/g,'');
  const key=await crypto.subtle.importKey('pkcs8',Uint8Array.from(atob(pem),x=>x.charCodeAt(0)),{name:'RSASSA-PKCS1-v1_5',hash:'SHA-256'},false,['sign']);
  const signature=new Uint8Array(await crypto.subtle.sign('RSASSA-PKCS1-v1_5',key,encoder.encode(input)));
  const res=await fetcher(tokenEndpoint,{method:'POST',redirect:'error',signal:AbortSignal.timeout(5500),body:new URLSearchParams({grant_type:'urn:ietf:params:oauth:grant-type:jwt-bearer',assertion:input+'.'+encode(signature)})});
  if(!res.ok)throw Error('oauth');
  const result=await res.json();
  if(typeof result.access_token!=='string'||!Number.isFinite(result.expires_in))throw Error('oauth');
  cache={account:account.private_key,email:account.client_email,token:result.access_token,expires:now()+Math.max(0,result.expires_in-90)*1000};
  return cache.token;
 }
 return async req=>{
  if(req.method!=='POST')return new Response(null,{status:405});
  const auth=req.headers.get('authorization')||'',bearer=auth.startsWith('Bearer ')?auth.slice(7):'';
  let allowed=Boolean(cronSecret&&bearer&&cronSecret===bearer);
  if(!allowed&&bearer&&typeof verifyCron==='function'){try{allowed=await verifyCron(bearer)===true}catch{}}
  if(!allowed)return new Response(null,{status:401});
  const action=(await req.json().catch(()=>({})))?.action;
  if(action!=='preflight'&&action!=='dispatch')return response({error:'Ação inválida'},400);
  let resolved=account;
  if(typeof loadAccount==='function'){
   try{resolved=await loadAccount()}catch{resolved=null}
  }
  if(!url||!serviceKey||!/^[-a-z0-9]+$/.test(resolved?.project_id||'')||!resolved?.private_key||!resolved?.client_email||(expectedProject&&resolved.project_id!==expectedProject))return response({ready:false,phase:'firebase_credentials',dispatched:false},503);
  let access;
  try{access=await oauth(resolved);if(!access)throw Error('oauth')}catch{return response({ready:false,phase:'firebase_oauth',dispatched:false},503)}
  // Preflight never claims notifications. Missing Google credentials never
  // consume a pending event. This endpoint only accesses merchant RPCs.
  if(action==='preflight')return response({ready:true,phase:'firebase_oauth',dispatched:false});
  try{
   const events=await rpc('pitacco_claim_merchant_push');
   if(!Array.isArray(events))throw Error('database');
   const send=async event=>{
    const result=await fetcher('https://fcm.googleapis.com/v1/projects/'+resolved.project_id+'/messages:send',{method:'POST',redirect:'error',signal:AbortSignal.timeout(5500),headers:{authorization:'Bearer '+access,'content-type':'application/json'},body:JSON.stringify(merchantFirebaseMessage(event))});
    const payload=result.ok?null:await result.json().catch(()=>null);
    const status=result.ok?'sent':payload?.error?.details?.some(d=>d.errorCode==='UNREGISTERED')?'invalid':result.status===400?'rejected':'retry';
    if(status!=='retry')await rpc('pitacco_finish_merchant_push',{p_event:event.event_id,p_token:event.token,p_result:status});
    return status;
   };
   const results=await Promise.allSettled(events.map(send));
   return response({processed:results.length,sent:results.filter(r=>r.status==='fulfilled'&&r.value==='sent').length,retry:results.filter(r=>r.status==='rejected'||r.value==='retry').length});
  }catch{return response({error:'Não foi possível despachar notificações'},502)}
 };
}
