import {createPartnerWebhookReceiver} from './handler.mjs';
import {openCredentials} from '../_shared/integration-credential-crypto.mjs';
const env=(k:string)=>Deno.env.get(k)||'';
const url=env('SUPABASE_URL'),serviceKey=env('SUPABASE_SERVICE_ROLE_KEY'),keyId=env('PITACCO_INTEGRATION_MASTER_KEY_ID');
let key:Uint8Array|null=null;
try{const encoded=env('PITACCO_INTEGRATION_MASTER_KEY');if(/^[A-Za-z0-9+/]{43}=$/.test(encoded)){const bytes=Uint8Array.from(atob(encoded),c=>c.charCodeAt(0));if(bytes.length===32&&btoa(String.fromCharCode(...bytes))===encoded)key=bytes;}}catch{/* unavailable */}
async function rpc(name:string,payload:unknown){
 if(!url||!serviceKey)throw Error('unavailable');
 const r=await fetch(new URL('/rest/v1/rpc/'+name,url),{method:'POST',headers:{apikey:serviceKey,authorization:'Bearer '+serviceKey,'content-type':'application/json'},body:JSON.stringify(payload),redirect:'error',signal:AbortSignal.timeout(6000)});
 if(!r.ok)throw Error('unavailable');return r.json();
}
function receiver(provider:'uber-direct'|'lalamove',prefix:string){
 return createPartnerWebhookReceiver({provider,
  loadAccount:async()=>{
   if(env(prefix+'_SANDBOX_ENABLED')!=='true'||!key)return null;
   const id=env(prefix+'_SANDBOX_ACCOUNT_ID');
   if(!/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(id))return null;
   const a=await rpc('pitacco_partner_webhook_runtime',{p_account:id,p_provider:provider});
   if(a?.id!==id||a.provider!==provider||a.environment!=='sandbox'||a.envelope?.key_id!==keyId||!Number.isSafeInteger(a.revision)||a.revision<1)return null;
   const fields=await openCredentials(a.envelope,{provider,environment:'sandbox',storeId:null,revision:a.revision},async()=>key);
   const base={id,provider,environment:'sandbox',environmentVerified:true,enabled:true,credentialRevision:a.revision};
   if(provider==='lalamove')return {...base,apiKey:fields.api_key,apiSecret:fields.api_secret};
   // Dedicated signing key from Uber Dashboard; do not substitute OAuth secret.
   // Operator-side enrollment and protected rotation must be completed before enablement.
   const signingKey=env(prefix+'_SANDBOX_SIGNING_KEY');
   if(!signingKey)return null;
   return {...base,customerId:a.account_reference,signingKey};
  },
  record:(payload:unknown)=>rpc('pitacco_partner_inbox_record',payload)
 });
}
const uber=receiver('uber-direct','PITACCO_UBER_WEBHOOK');
const lalamove=receiver('lalamove','PITACCO_LALAMOVE_WEBHOOK');
Deno.serve(req=>{
 const p=new URL(req.url).pathname;
 if(p==='/integration-partner-webhook/uber-direct/sandbox'||p==='/functions/v1/integration-partner-webhook/uber-direct/sandbox')return uber(req);
 if(p==='/integration-partner-webhook/lalamove/sandbox'||p==='/functions/v1/integration-partner-webhook/lalamove/sandbox')return lalamove(req);
 return Response.json({error:'not_found'},{status:404,headers:{'cache-control':'no-store'}});
});
