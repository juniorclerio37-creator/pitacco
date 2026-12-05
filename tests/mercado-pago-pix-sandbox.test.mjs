import test from 'node:test';
import assert from 'node:assert/strict';
import {createSandboxPix,readSandboxPix} from '../supabase/functions/_shared/mercado-pago-pix-sandbox.mjs';
const now=Date.parse('2026-12-05T12:00:00Z');
const context={store_id:'00100000-0000-0000-0000-000000000001',environment:'sandbox',live_mode:'false',merchant_user_id:'12345',access_token:'TEST-fixture',expires_at:'2026-12-06T12:00:00Z'};
const attempt={id:'00100000-0000-0000-0000-000000000002',store_id:context.store_id,amount_cents:100,payment_id:'111'};
const payer={email:'buyer@example.invalid',identification_type:'CPF',identification_number:'19119119100'};
const body={id:111,live_mode:false,collector_id:12345,external_reference:'pitacco-mp-test-'+attempt.id,payment_method_id:'pix',currency_id:'BRL',transaction_amount:1,status:'pending',point_of_interaction:{transaction_data:{qr_code:'000201fixturetestonly123456789',qr_code_base64:'YWJjZA=='}}};
test('sandbox Pix uses merchant OAuth token and fixed attempt idempotency key; no split',async()=>{
 const fetcher=async(url,o)=>{assert.equal(url,'https://api.mercadopago.com/v1/payments');assert.equal(o.headers.authorization,'Bearer TEST-fixture');assert.equal(o.headers['X-Idempotency-Key'],attempt.id);assert.equal(o.redirect,'error');const data=JSON.parse(o.body);assert.equal(data.transaction_amount,1);assert.equal(data.payment_method_id,'pix');assert.equal(data.external_reference,body.external_reference);assert.ok(!('application_fee' in data));return Response.json(body)};
 const r=await createSandboxPix(context,attempt,payer,{fetcher,now});assert.equal(r.status,'pending');assert.equal(r.payment_id,'111');assert.ok(r.qr_code);
});
test('reject live credentials, different store, expired token, large amount before network',async()=>{
 let calls=0;const fetcher=()=>{calls++;return Response.json(body)};
 for(const [ctx,a] of [[{...context,live_mode:'true'},attempt],[{...context,expires_at:'2026-12-04T12:00:00Z'},attempt],[context,{...attempt,store_id:'other'}],[context,{...attempt,amount_cents:100000}]])await assert.rejects(createSandboxPix(ctx,a,payer,{fetcher,now}));
 assert.equal(calls,0);
});
test('reject response from live mode, wrong collector, amount, reference or method',async()=>{
 for(const changes of [{live_mode:true},{collector_id:999},{transaction_amount:5},{external_reference:'another-attempt'},{payment_method_id:'credit_card'}])await assert.rejects(createSandboxPix(context,attempt,payer,{now,fetcher:async()=>Response.json({...body,...changes})}),/payment_scope_unconfirmed/);
});
test('status read binds exact payment id, store, collector, amount, sandbox and attempt',async()=>{
 const fetcher=async(url,o)=>{assert.equal(url,'https://api.mercadopago.com/v1/payments/111');assert.equal(o.method,'GET');return Response.json({...body,status:'approved'})};
 assert.equal((await readSandboxPix(context,attempt,'111',{fetcher,now})).status,'approved');
 await assert.rejects(readSandboxPix(context,attempt,'112',{fetcher,now}));
});
test('uncertain transport outcome never retries automatically',async()=>{
 let calls=0;await assert.rejects(createSandboxPix(context,attempt,payer,{now,fetcher:async()=>{calls++;throw Error('timeout')}}),/payment_outcome_unknown/);assert.equal(calls,1);
});
