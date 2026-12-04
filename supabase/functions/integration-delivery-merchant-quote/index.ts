import {createMerchantQuoteHandler} from './handler.mjs';
import {createMerchantQuoteRunner} from '../_shared/integration-delivery-merchant-quote-runner.mjs';
const env=(k:string)=>Deno.env.get(k)||'';
const url=env('SUPABASE_URL'),publicKey=env('SUPABASE_ANON_KEY'),serviceKey=env('SUPABASE_SERVICE_ROLE_KEY'),keyId=env('PITACCO_INTEGRATION_MASTER_KEY_ID');
let masterKey:Uint8Array|null=null;
try{const s=env('PITACCO_INTEGRATION_MASTER_KEY');if(/^[A-Za-z0-9+/]{43}=$/.test(s)){const b=Uint8Array.from(atob(s),c=>c.charCodeAt(0));if(b.length===32&&btoa(String.fromCharCode(...b))===s)masterKey=b}}catch{/* unavailable */}
async function rpc(name:string,body:unknown,auth:string,key:string){
 const r=await fetch(new URL('/rest/v1/rpc/'+name,url),{method:'POST',headers:{authorization:auth,apikey:key,'content-type':'application/json'},body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(6000)});
 if(!r.ok)throw Error('rpc_unavailable');return r.json();
}
const enabled=env('PITACCO_DELIVERY_MERCHANT_QUOTE_ENABLED')==='true'&&!!(url&&publicKey&&serviceKey&&keyId&&masterKey);
Deno.serve(createMerchantQuoteHandler({enabled,authorize:(body:unknown,auth:string)=>{
 if(auth==='Bearer '+serviceKey||auth==='Bearer '+publicKey)throw Error('unauthorized');
 return rpc('pitacco_merchant_delivery_quote_authorize',body,auth,publicKey);
},run:enabled&&masterKey?createMerchantQuoteRunner({rpc:(name:string,body:unknown)=>rpc(name,body,'Bearer '+serviceKey,serviceKey),keyId,masterKey}):null}));
