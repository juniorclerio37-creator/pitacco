import {createUberMerchantSetup} from './handler.mjs';
const env=(n:string)=>Deno.env.get(n)||'';
const url=env('SUPABASE_URL'),anon=env('SUPABASE_ANON_KEY'),service=env('SUPABASE_SERVICE_ROLE_KEY'),keyId=env('PITACCO_INTEGRATION_MASTER_KEY_ID');
let master:Uint8Array|null=null;
try{const b=env('PITACCO_INTEGRATION_MASTER_KEY');if(/^[A-Za-z0-9+/]{43}=$/.test(b)){const a=Uint8Array.from(atob(b),c=>c.charCodeAt(0));if(a.length===32&&btoa(String.fromCharCode(...a))===b)master=a}}catch{/* disabled */}
async function rpc(name:string,body:unknown,key:string,authorization:string){
 const r=await fetch(new URL('/rest/v1/rpc/'+name,url),{method:'POST',headers:{apikey:key,authorization,'content-type':'application/json'},body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(6000)});
 if(!r.ok)throw Error('rpc_unavailable');return r.json();
}
Deno.serve(createUberMerchantSetup({
 enabled:env('PITACCO_UBER_MERCHANT_SETUP_ENABLED')==='true'&&!!(url&&anon&&service&&keyId&&master),
 claim:(p:unknown,auth:string)=>{if(auth==='Bearer '+service)throw Error('manager_required');return rpc('pitacco_uber_merchant_claim',p,anon,auth)},
 begin:(p:unknown)=>rpc('pitacco_uber_merchant_begin',p,service,'Bearer '+service),
 commit:(p:unknown)=>rpc('pitacco_uber_merchant_commit',p,service,'Bearer '+service),
 keyId,masterKey:master
}));
