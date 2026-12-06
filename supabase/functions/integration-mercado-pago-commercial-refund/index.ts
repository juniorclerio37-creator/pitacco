import {createRefundTick} from './handler.mjs';
import {runCommercialRefund} from '../_shared/mercado-pago-commercial-refund-worker.mjs';

const env=(name:string)=>Deno.env.get(name)||'';
const url=env('SUPABASE_URL'),service=env('SUPABASE_SERVICE_ROLE_KEY');
const keyId=env('PITACCO_INTEGRATION_MASTER_KEY_ID');
let masterKey:Uint8Array|null=null;
try{
 const encoded=env('PITACCO_INTEGRATION_MASTER_KEY');
 if(/^[A-Za-z0-9+/]{43}=$/.test(encoded)){
  const bytes=Uint8Array.from(atob(encoded),c=>c.charCodeAt(0));
  if(bytes.length===32&&btoa(String.fromCharCode(...bytes))===encoded)masterKey=bytes;
 }
}catch{/* Fail closed. */}
async function rpc(name:string,body:unknown){
 const response=await fetch(new URL('/rest/v1/rpc/'+name,url),{
  method:'POST',redirect:'error',signal:AbortSignal.timeout(6000),
  headers:{apikey:service,authorization:'Bearer '+service,'content-type':'application/json'},
  body:JSON.stringify(body)
 });
 if(!response.ok)throw Error('rpc_unavailable');
 return response.json();
}

Deno.serve(createRefundTick({
 enabled:env('PITACCO_MP_COMMERCIAL_REFUND_ENABLED')==='true'&&!!(url&&service&&keyId&&masterKey),
 schedulerKey:env('PITACCO_MP_COMMERCIAL_REFUND_SCHEDULER_KEY'),
 runOne:()=>runCommercialRefund({rpc,keyId,masterKey})
}));
