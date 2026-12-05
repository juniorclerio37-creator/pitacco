import test from 'node:test';
import assert from 'node:assert/strict';
import {createCommercialPix,readCommercialPix,recoverCommercialPix} from '../supabase/functions/_shared/mercado-pago-pix-commercial.mjs';
const now=Date.parse('2026-12-05T20:00:00Z');
const store='00000000-0000-4000-8000-000000000001';
const c={environment:'production',live_mode:'true',confirmed:true,commercial_pix_enabled:true,store_id:store,merchant_user_id:'456',access_token:'APP_USR-fixture',expires_at:'2027-01-01T00:00:00Z'};
const a={id:'00000000-0000-4000-8000-000000000002',checkout_id:'00000000-0000-4000-8000-000000000003',store_id:store,merchant_user_id:'456',amount_cents:4255,currency:'BRL',authorized:true,dispatch_state:'claimed',expires_at:'2026-12-05T20:31:00Z'};
const body={id:789,live_mode:true,collector_id:456,external_reference:'pitacco-mp-checkout-'+a.id,payment_method_id:'pix',currency_id:'BRL',transaction_amount:42.55,status:'pending',date_last_updated:'2026-12-05T20:00:00Z',date_of_expiration:a.expires_at,point_of_interaction:{transaction_data:{qr_code:'fixture-qr-code-1234567890',qr_code_base64:'aGVsbG8gd29ybGQ='}}};
test('read exact payment and reject divergent amount, reference and merchant',async()=>{
 const intent={...a,payment_id:'789'};
 const result=await readCommercialPix(c,intent,{now,fetcher:async(url,o)=>{assert.equal(o.method,'GET');assert.equal(url,'https://api.mercadopago.com/v1/payments/789');return Response.json(body)}});
 assert.equal(result.amount_cents,4255);assert.equal(result.qr_code,body.point_of_interaction.transaction_data.qr_code);
 for(const patch of [{id:790},{collector_id:999},{transaction_amount:42.54},{currency_id:'USD'},{external_reference:'wrong'},{live_mode:false},{payment_method_id:'card'},{date_last_updated:'bad'}])await assert.rejects(readCommercialPix(c,intent,{now,fetcher:async()=>Response.json({...body,...patch})}));
});
test('expired and approved payments do not return a payable QR',async()=>{
 for(const patch of [{status:'approved'},{date_of_expiration:'2026-12-05T19:00:00Z'}]){
 const result=await readCommercialPix(c,{...a,payment_id:'789'},{now,fetcher:async()=>Response.json({...body,...patch})});
 assert.equal(result.qr_code,undefined);
 }
});
test('recovery searches then reads; no payment creation on unknown outcome',async()=>{
 let calls=0;
 const result=await recoverCommercialPix(c,{...a,dispatch_state:'unknown'},{now,fetcher:async(url,o)=>{assert.equal(o.method,'GET');return Response.json(++calls===1?{results:[{id:789}],paging:{total:1}}:body)}});
 assert.equal(result.payment_id,'789');assert.equal(calls,2);
 await assert.rejects(recoverCommercialPix(c,a,{now,fetcher:async()=>Response.json({results:[],paging:{total:0}})}),{message:'payment_not_found'});
});
test('invalid authorization never dispatches',async()=>{
 await assert.rejects(createCommercialPix({...c,commercial_pix_enabled:false},a,{}, {now,fetcher:async()=>assert.fail('unexpected call')}));
 await assert.rejects(createCommercialPix(c,{...a,authorized:false},{}, {now,fetcher:async()=>assert.fail('unexpected call')}));
});

test('creates exactly one Pix using the immutable server amount and idempotency key',async()=>{
 let calls=0;
 const payer={email:'buyer@example.com',identification_type:'CPF',identification_number:'12345678909'};
 const result=await createCommercialPix(c,a,payer,{now,fetcher:async(url,o)=>{
  calls++;assert.equal(url,'https://api.mercadopago.com/v1/payments');assert.equal(o.method,'POST');
  assert.equal(o.headers['X-Idempotency-Key'],a.id);assert.equal(o.headers.authorization,'Bearer '+c.access_token);
  assert.deepEqual(JSON.parse(o.body),{transaction_amount:42.55,payment_method_id:'pix',description:'Pedido Pitacco',external_reference:body.external_reference,notification_url:'https://pitacco.com.br/api/integrations/webhooks/mercado-pago/production',date_of_expiration:new Date(a.expires_at).toISOString(),payer:{email:payer.email,identification:{type:'CPF',number:payer.identification_number}}});
  return Response.json(body);
 }});
 assert.equal(calls,1);assert.equal(result.payment_id,'789');assert.equal(result.status,'pending');assert.equal(result.amount_cents,4255);assert.equal(result.qr_code,body.point_of_interaction.transaction_data.qr_code);assert.equal(result.qr_code_base64,body.point_of_interaction.transaction_data.qr_code_base64);
});
test('ambiguous creation never retries POST automatically',async()=>{
 const payer={email:'buyer@example.com',identification_type:'CPF',identification_number:'12345678909'};
 let calls=0;
 await assert.rejects(createCommercialPix(c,a,payer,{now,fetcher:async(_url,o)=>{calls++;assert.equal(o.method,'POST');throw Error('network lost')}}),{message:'payment_outcome_unknown'});
 assert.equal(calls,1);
 for(const intent of [{...a,dispatch_state:'unknown'},{...a,payment_id:'789'},{...a,store_id:'00000000-0000-4000-8000-000000000004'},{...a,expires_at:'2026-12-05T20:01:00Z'}]){
  await assert.rejects(createCommercialPix(c,intent,payer,{now,fetcher:async()=>assert.fail('unexpected POST')}));
 }
});
