import {createRegistrationHandler} from './handler.mjs';
const env=(n:string)=>Deno.env.get(n)||'';
const url=env('SUPABASE_URL'),anon=env('SUPABASE_ANON_KEY'),service=env('SUPABASE_SERVICE_ROLE_KEY'),keyId=env('PITACCO_INTEGRATION_MASTER_KEY_ID');
let master:Uint8Array|null=null;
try{const b=env('PITACCO_INTEGRATION_MASTER_KEY');if(/^[A-Za-z0-9+/]{43}=$/.test(b)){const a=Uint8Array.from(atob(b),c=>c.charCodeAt(0));if(a.length===32&&btoa(String.fromCharCode(...a))===b)master=a}}catch{/* disabled */}
async function rpc(name:string,body:unknown,key:string,authorization:string){
 const r=await fetch(new URL('/rest/v1/rpc/'+name,url),{method:'POST',headers:{apikey:key,authorization,'content-type':'application/json'},body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(6000)});
 if(!r.ok)throw Error('rpc_unavailable');return r.json();
}
Deno.serve(createRegistrationHandler({
 enabled:env('PITACCO_LALAMOVE_MERCHANT_REGISTRATION_ENABLED')==='true'&&env('PITACCO_LALAMOVE_MERCHANT_WEBHOOK_ENABLED')==='true'&&!!(url&&anon&&service&&keyId&&master),
 claim:(p:unknown,auth:string)=>{if(auth==='Bearer '+service)throw Error('manager_required');return rpc('pitacco_lalamove_webhook_registration_claim',p,anon,auth)},
 begin:(p:unknown)=>rpc('pitacco_lalamove_webhook_registration_begin',p,service,'Bearer '+service),
 finish:(p:unknown)=>rpc('pitacco_lalamove_webhook_registration_finish',p,service,'Bearer '+service),
 resolveKey:async(id:string)=>{if(!master||id!==keyId)throw Error('unknown_key');return master}
}));
