import {createCommercialCheckoutHandler} from './handler.mjs';
const env=(name:string)=>Deno.env.get(name)||'';
let masterKey:Uint8Array|null=null;
try{
 const encoded=env('PITACCO_INTEGRATION_MASTER_KEY');
 if(/^[A-Za-z0-9+/]{43}=$/.test(encoded)){
  const bytes=Uint8Array.from(atob(encoded),c=>c.charCodeAt(0));
  if(bytes.length===32&&btoa(String.fromCharCode(...bytes))===encoded)masterKey=bytes;
 }
}catch{/* Fail closed. */}
Deno.serve(createCommercialCheckoutHandler({
 enabled:env('PITACCO_MP_COMMERCIAL_PIX_ENABLED')==='true',
 relayKey:env('PITACCO_MP_COMMERCIAL_CHECKOUT_RELAY_KEY'),
 supabaseUrl:env('SUPABASE_URL'),serviceKey:env('SUPABASE_SERVICE_ROLE_KEY'),
 keyId:env('PITACCO_INTEGRATION_MASTER_KEY_ID'),masterKey
}));
