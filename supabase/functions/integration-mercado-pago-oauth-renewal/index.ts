import {createRenewalTick} from './handler.mjs';
import {runMercadoPagoRenewals} from '../_shared/mercado-pago-oauth-renewal-worker.mjs';
const env=(name:string)=>Deno.env.get(name)||'';
const url=env('SUPABASE_URL'),service=env('SUPABASE_SERVICE_ROLE_KEY'),keyId=env('PITACCO_INTEGRATION_MASTER_KEY_ID');
let master:Uint8Array|null=null;
try{
 const encoded=env('PITACCO_INTEGRATION_MASTER_KEY');
 if(/^[A-Za-z0-9+/]{43}=$/.test(encoded)){
  const bytes=Uint8Array.from(atob(encoded),c=>c.charCodeAt(0));
  if(bytes.length===32&&btoa(String.fromCharCode(...bytes))===encoded)master=bytes;
 }
}catch{/* Fail closed. */}
async function rpc(name:string,body:unknown){
 const response=await fetch(new URL('/rest/v1/rpc/'+name,url),{method:'POST',headers:{apikey:service,authorization:'Bearer '+service,'content-type':'application/json'},body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(6000)});
 if(!response.ok)throw Error('rpc_unavailable');
 return response.json();
}
const enabled=env('PITACCO_MP_OAUTH_RENEWAL_ENABLED')==='true'&&!!(url&&service&&keyId&&master);
Deno.serve(createRenewalTick({
 enabled,schedulerKey:env('PITACCO_MP_OAUTH_RENEWAL_SCHEDULER_KEY'),
 renewOne:enabled&&master?()=>runMercadoPagoRenewals({enabled:true,rpc,keyId,masterKey:master,limit:1}):null
}));
