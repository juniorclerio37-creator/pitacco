import {createOwnerPushReadiness} from './handler.mjs';
import {loadFirebaseAccount} from './firebase-account.mjs';
const url=Deno.env.get('SUPABASE_URL'),serviceKey=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
let account=null;
try{account=JSON.parse(Deno.env.get('PITACCO_FCM_SERVICE_ACCOUNT')??'null')}catch{}
Deno.serve(createOwnerPushReadiness({
 url,serviceKey,
 cronSecret:Deno.env.get('PITACCO_PUSH_CRON_SECRET'),
 account,
 loadAccount:()=>loadFirebaseAccount(url,serviceKey,account)
}));
