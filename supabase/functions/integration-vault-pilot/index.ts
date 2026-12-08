import {createIntegrationVaultPilot} from './handler.mjs';
const env=(key:string)=>Deno.env.get(key)||'';
let masterKey:Uint8Array|null=null;
try{
 const encoded=env('PITACCO_INTEGRATION_MASTER_KEY');
 if(/^[A-Za-z0-9+/]{43}=$/.test(encoded)){
  const bytes=Uint8Array.from(atob(encoded),c=>c.charCodeAt(0));
  if(bytes.length===32&&btoa(String.fromCharCode(...bytes))===encoded)masterKey=bytes;
 }
}catch{/* Missing or malformed key leaves the function unavailable. */}
Deno.serve(createIntegrationVaultPilot({
 supabaseUrl:env('SUPABASE_URL'),publicKey:env('SUPABASE_ANON_KEY'),
 serviceKey:env('SUPABASE_SERVICE_ROLE_KEY'),keyId:env('PITACCO_INTEGRATION_MASTER_KEY_ID'),masterKey,
 ifoodProductionId:env('IFOOD_PRODUCTION_CLIENT_ID'),ifoodDistributedId:env('IFOOD_DISTRIBUTED_CLIENT_ID'),ifoodDistributedConfigured:Boolean(env('IFOOD_DISTRIBUTED_CLIENT_SECRET'))
}));
