import {createMerchantOrderPush} from './handler.mjs';
let account=null;
try{account=JSON.parse(Deno.env.get('PITACCO_FCM_SERVICE_ACCOUNT')??'null')}catch{}
Deno.serve(createMerchantOrderPush({
 url:Deno.env.get('SUPABASE_URL'),serviceKey:Deno.env.get('SUPABASE_SERVICE_ROLE_KEY'),
 account,cronSecret:Deno.env.get('PITACCO_MERCHANT_PUSH_CRON_SECRET')
}));
// Separate bearer from courier dispatch; do not reuse the courier scheduler.
// In VPS use the corresponding server-only credentials, never bundle in APK.
