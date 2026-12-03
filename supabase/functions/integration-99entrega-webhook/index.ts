import {create99EntregaWebhookReceiver} from './handler.mjs';
const env=(k:string)=>Deno.env.get(k)||'';
const url=env('SUPABASE_URL'),serviceKey=env('SUPABASE_SERVICE_ROLE_KEY');
Deno.serve(create99EntregaWebhookReceiver({
 // Explicit sandbox pilot provisioning only. Do not switch on in production or
 // substitute any legacy provider credentials. The account record must also be enabled.
 loadAccount:async()=>env('PITACCO_99ENTREGA_WEBHOOK_SANDBOX_ENABLED')==='true'?{
  id:env('PITACCO_99ENTREGA_WEBHOOK_SANDBOX_ACCOUNT_ID'),environment:'sandbox',enabled:true,
  secret:env('PITACCO_99ENTREGA_WEBHOOK_SANDBOX_SECRET'),encoding:env('PITACCO_99ENTREGA_WEBHOOK_SANDBOX_ENCODING')
 }:null,
 record:async(payload:unknown)=>{
  if(!url||!serviceKey)throw Error('unavailable');
  const response=await fetch(new URL('/rest/v1/rpc/pitacco_99entrega_inbox_record',url),{
   method:'POST',headers:{apikey:serviceKey,authorization:'Bearer '+serviceKey,'content-type':'application/json'},
   body:JSON.stringify(payload),redirect:'error',signal:AbortSignal.timeout(6000)
  });
  if(!response.ok)throw Error('persistence_failed');
  return response.json();
 }
}));
