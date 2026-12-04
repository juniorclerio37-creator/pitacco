import {createMerchantLalamoveSetup} from './handler.mjs';
const env=(k:string)=>Deno.env.get(k)||'';
let masterKey:Uint8Array|null=null;
try{const s=env('PITACCO_INTEGRATION_MASTER_KEY');if(/^[A-Za-z0-9+/]{43}=$/.test(s)){const b=Uint8Array.from(atob(s),c=>c.charCodeAt(0));if(b.length===32&&btoa(String.fromCharCode(...b))===s)masterKey=b}}catch{/* unavailable */}
Deno.serve(createMerchantLalamoveSetup({supabaseUrl:env('SUPABASE_URL'),publicKey:env('SUPABASE_ANON_KEY'),serviceKey:env('SUPABASE_SERVICE_ROLE_KEY'),keyId:env('PITACCO_INTEGRATION_MASTER_KEY_ID'),masterKey}));
