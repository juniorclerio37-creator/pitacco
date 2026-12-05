import {reconcileCommercialWebhook} from '../_shared/mercado-pago-commercial-webhook.mjs';
import {reconcilePilotWebhook} from '../_shared/mercado-pago-pilot-webhook-confirmation.mjs';
import {createMercadoPagoProductionReceiver} from './handler.mjs';
import {openCredentials} from '../_shared/integration-credential-crypto.mjs';
const env=(name:string)=>Deno.env.get(name)||'';
const url=env('SUPABASE_URL'),serviceKey=env('SUPABASE_SERVICE_ROLE_KEY'),keyId=env('PITACCO_INTEGRATION_MASTER_KEY_ID');
let key:Uint8Array|null=null;
try{const encoded=env('PITACCO_INTEGRATION_MASTER_KEY');if(/^[A-Za-z0-9+/]{43}=$/.test(encoded)){const bytes=Uint8Array.from(atob(encoded),c=>c.charCodeAt(0));if(bytes.length===32&&btoa(String.fromCharCode(...bytes))===encoded)key=bytes;}}catch{/* fail closed */}
async function rpc(name:string,payload:unknown){
 if(!url||!serviceKey)throw Error('unavailable');
 const response=await fetch(new URL('/rest/v1/rpc/'+name,url),{method:'POST',headers:{apikey:serviceKey,authorization:'Bearer '+serviceKey,'content-type':'application/json'},body:JSON.stringify(payload),redirect:'error',signal:AbortSignal.timeout(6000)});
 if(!response.ok)throw Error('unavailable');return response.json();
}
Deno.serve(createMercadoPagoProductionReceiver({
 relayKey:env('PITACCO_PARTNER_WEBHOOK_RELAY_KEY'),
 enabled:env('PITACCO_MP_WEBHOOK_PRODUCTION_ENABLED')==='true',
 loadCredential:async()=>{
  if(!key)return null;
  const e=await rpc('pitacco_mp_webhook_production_envelope',{});
  if(e?.key_id!==keyId||!Number.isSafeInteger(e.revision)||e.revision<1)return null;
  const fields=await openCredentials(e,{provider:'mercado-pago',environment:'production',storeId:null,revision:e.revision},async()=>key);
  return {revision:e.revision,secret:fields.webhook_secret};
 },
 record:async(payload:{p_payment_id:string})=>{
  const receipt=await rpc('pitacco_mp_webhook_production_record',payload);
  if(receipt?.recorded===true){
   if(!key)throw Error('unavailable');
   await reconcilePilotWebhook(payload.p_payment_id,{rpc,keyId,masterKey:key});
   if(env('PITACCO_MP_COMMERCIAL_WEBHOOK_ENABLED')==='true')await reconcileCommercialWebhook(payload.p_payment_id,{rpc,keyId,masterKey:key});
  }
  return receipt;
 }
}));
