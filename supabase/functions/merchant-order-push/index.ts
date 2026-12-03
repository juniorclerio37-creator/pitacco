import {createMerchantOrderPush} from './handler.mjs';
// Reuse the server-only Firebase account stored in the existing Vault. No
// credential is returned to the caller. Authenticate the separate merchant
// cron bearer before retrieving it.
const url=Deno.env.get('SUPABASE_URL');
const serviceKey=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
async function rpc(name:string,body:Record<string,unknown>={}){
 if(!url||!serviceKey)throw Error('configuration');
 const r=await fetch(new URL('/rest/v1/rpc/'+name,url),{
  method:'POST',redirect:'error',signal:AbortSignal.timeout(5500),
  headers:{apikey:serviceKey,authorization:'Bearer '+serviceKey,'content-type':'application/json'},
  body:JSON.stringify(body)
 });
 if(!r.ok)throw Error('database');
 return r.json();
}
Deno.serve(createMerchantOrderPush({
 url,serviceKey,expectedProject:'pitacco-f30dd',
 verifyCron:async(token:string)=>/^[a-f0-9]{64}$/.test(token)&&await rpc('pitacco_verify_merchant_push_cron',{p_token:token})===true,
 loadAccount:async()=>{
  const value=await rpc('pitacco_firebase_runtime_account');
  if(!value||typeof value!=='object'||Array.isArray(value))throw Error('configuration');
  return value;
 }
}));
