import {createMercadoPagoProductionOAuth} from './handler.mjs';
const env=(name:string)=>Deno.env.get(name)||'';
let masterKey:Uint8Array|null=null;
try{
 const encoded=env('PITACCO_INTEGRATION_MASTER_KEY');
 if(/^[A-Za-z0-9+/]{43}=$/.test(encoded)){
  const bytes=Uint8Array.from(atob(encoded),c=>c.charCodeAt(0));
  if(bytes.length===32&&btoa(String.fromCharCode(...bytes))===encoded)masterKey=bytes;
 }
}catch{/* Fail closed. */}
Deno.serve(createMercadoPagoProductionOAuth({
 enabled:env('PITACCO_MP_PRODUCTION_OAUTH_PILOT_ENABLED')==='true',
 supabaseUrl:env('SUPABASE_URL'),publicKey:env('SUPABASE_ANON_KEY'),
 serviceKey:env('SUPABASE_SERVICE_ROLE_KEY'),keyId:env('PITACCO_INTEGRATION_MASTER_KEY_ID'),masterKey
}));
