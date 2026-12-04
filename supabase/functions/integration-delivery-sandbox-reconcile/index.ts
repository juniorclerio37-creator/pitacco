import {createReconciliationTick} from './handler.mjs';
import {createSandboxReconciler} from '../_shared/integration-delivery-sandbox-reconcile.mjs';
const env=(n:string)=>Deno.env.get(n)||'';
const url=env('SUPABASE_URL'),service=env('SUPABASE_SERVICE_ROLE_KEY'),keyId=env('PITACCO_INTEGRATION_MASTER_KEY_ID');
let master:Uint8Array|null=null;
try{const b=env('PITACCO_INTEGRATION_MASTER_KEY');if(/^[A-Za-z0-9+/]{43}=$/.test(b)){const a=Uint8Array.from(atob(b),c=>c.charCodeAt(0));if(a.length===32&&btoa(String.fromCharCode(...a))===b)master=a}}catch{/* disabled */}
async function rpc(name:string,body:unknown){
 const r=await fetch(new URL('/rest/v1/rpc/'+name,url),{method:'POST',headers:{apikey:service,authorization:'Bearer '+service,'content-type':'application/json'},body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(6000)});
 if(!r.ok)throw Error('rpc_unavailable');return r.json();
}
const enabled=env('PITACCO_DELIVERY_SANDBOX_RECONCILE_ENABLED')==='true'&&!!(url&&service&&keyId&&master);
Deno.serve(createReconciliationTick({enabled,schedulerKey:env('PITACCO_DELIVERY_SANDBOX_RECONCILE_KEY'),reconcileOne:enabled&&master?createSandboxReconciler({rpc,keyId,masterKey:master}):null}));
