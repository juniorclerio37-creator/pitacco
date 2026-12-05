import test from 'node:test';
import assert from 'node:assert/strict';
import {webcrypto} from 'node:crypto';
if(!globalThis.crypto)globalThis.crypto=webcrypto;
import {sealCredentials} from '../supabase/functions/_shared/integration-credential-crypto.mjs';
import {reconcilePilotWebhook} from '../supabase/functions/_shared/mercado-pago-pilot-webhook-confirmation.mjs';
const store='10000000-0000-4000-8000-000000000001',id='10000000-0000-4000-8000-000000000004',receipt='10000000-0000-4000-8000-000000000005';
const masterKey=new Uint8Array(32).fill(5),expires_at='2030-01-01T00:00:00.000Z',now=()=>Date.parse('2026-12-05T12:00:00Z');
const attempt={id,store_id:store,merchant_user_id:'456',amount_cents:100,authorized:true,dispatch_state:'recorded',payment_id:'987'};
const valid={id:987,collector_id:456,live_mode:true,external_reference:'pitacco-mp-pilot-'+id,payment_method_id:'pix',currency_id:'BRL',transaction_amount:1,status:'approved',date_last_updated:'2026-12-05T11:59:00Z'};
test('without signed known payment scope, no provider request or database mutation',async()=>{
 assert.deepEqual(await reconcilePilotWebhook('987',{rpc:async(n,p)=>{assert.equal(n,'pitacco_mp_pilot_webhook_scope');assert.deepEqual(p,{p_payment_id:'987'});return null},fetcher:()=>assert.fail('provider called'),keyId:'v1',masterKey,now}),{processed:false});
});
test('signed receipt triggers GET only; validates exact scope and provider timestamp before applying',async()=>{
 const credential={...await sealCredentials({access_token:'APP_USR-fixture',live_mode:'true',merchant_user_id:'456',expires_at},{provider:'mercado-pago',environment:'production',storeId:store,revision:1},'v1',masterKey),revision:1};
 let applications=0;
 const rpc=async(n,p)=>{
  if(n==='pitacco_mp_pilot_webhook_scope')return {receipt_id:receipt,attempt,credential,expires_at};
  assert.equal(n,'pitacco_mp_pilot_webhook_apply');applications++;
  assert.deepEqual(p,{p_receipt:receipt,p_attempt:id,p_payment_id:'987',p_store:store,p_merchant_user_id:'456',p_amount_cents:100,p_status:'approved',p_provider_updated_at:'2026-12-05T11:59:00.000Z'});
  return {processed:true,payment_status:'approved'};
 };
 const run=body=>reconcilePilotWebhook('987',{rpc,keyId:'v1',masterKey,now,fetcher:async(url,o)=>{assert.equal(url,'https://api.mercadopago.com/v1/payments/987');assert.equal(o.method,'GET');return Response.json(body)}});
 for(const body of [{...valid,collector_id:999},{...valid,transaction_amount:2},{...valid,live_mode:false},{...valid,external_reference:'other'},{...valid,date_last_updated:null}])await assert.rejects(run(body));
 assert.equal(applications,0);
 assert.deepEqual(await run(valid),{processed:true,payment_status:'approved'});assert.equal(applications,1);
});
