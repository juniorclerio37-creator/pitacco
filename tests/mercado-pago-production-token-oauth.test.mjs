import test from 'node:test';
import assert from 'node:assert/strict';
import {exchangeMercadoPagoProductionCode} from '../supabase/functions/_shared/mercado-pago-production-oauth.mjs';
const input={client_id:'12345',client_secret:'fake-secret',code:'fake-code',verifier:'a'.repeat(43)};
const valid={access_token:'APP_USR-fixture',refresh_token:'fake-refresh',user_id:456,expires_in:3600,scope:'read write offline_access',token_type:'bearer',live_mode:true};
test('production exchange requires confirmed live mode, never accepts sandbox token',async()=>{
 const result=await exchangeMercadoPagoProductionCode(input,{now:0,fetcher:async(url,o)=>{assert.equal(url,'https://api.mercadopago.com/oauth/token');assert.equal(JSON.parse(o.body).test_token,'false');return Response.json(valid)}});
 assert.equal(result.live_mode,'true');
 for(const patch of [{live_mode:false},{live_mode:null},{access_token:'TEST-fixture'},{scope:'read'},{user_id:0}])await assert.rejects(exchangeMercadoPagoProductionCode(input,{fetcher:async()=>Response.json({...valid,...patch})}));
});
