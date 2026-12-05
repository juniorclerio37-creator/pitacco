import test from 'node:test';
import assert from 'node:assert/strict';
import {createProductionPilotPix,readProductionPilotPix,recoverProductionPilotPix} from '../supabase/functions/_shared/mercado-pago-pix-production-pilot.mjs';
const store='10000000-0000-4000-8000-000000000001',id='10000000-0000-4000-8000-000000000002';
const context={environment:'production',live_mode:'true',confirmed:true,store_id:store,merchant_user_id:'456',access_token:'APP_USR-fixture',expires_at:'2030-01-01T00:00:00Z'};
const attempt={id,store_id:store,amount_cents:100,authorized:true,merchant_user_id:'456',dispatch_state:'claimed'};
const payer={email:'buyer@example.invalid',identification_type:'CPF',identification_number:'12345678901'};
const valid={live_mode:true,id:987,collector_id:456,external_reference:'pitacco-mp-pilot-'+id,payment_method_id:'pix',currency_id:'BRL',transaction_amount:1,status:'pending',point_of_interaction:{transaction_data:{qr_code:'fixture-qr-code-1234567890',qr_code_base64:'YWJjZA=='}}};
const now=0;
test('only authorized exact one-real pilot attempt can reach provider',async()=>{
 const fail=()=>assert.fail('unexpected provider call');
 for(const a of [{...attempt,authorized:false},{...attempt,amount_cents:101},{...attempt,merchant_user_id:'789'},{...attempt,dispatch_state:'unknown'},{...attempt,payment_id:'987'}])await assert.rejects(createProductionPilotPix(context,a,payer,{now,fetcher:fail}));
 for(const c of [{...context,confirmed:false},{...context,environment:'sandbox'},{...context,live_mode:'false'},{...context,access_token:'TEST-fake'}])await assert.rejects(createProductionPilotPix(c,attempt,payer,{now,fetcher:fail}));
});
test('creation uses confirmed seller token and immutable idempotency key, no split',async()=>{
 const result=await createProductionPilotPix(context,attempt,payer,{now,fetcher:async(url,o)=>{
  assert.equal(url,'https://api.mercadopago.com/v1/payments');assert.equal(o.method,'POST');assert.equal(o.headers.authorization,'Bearer APP_USR-fixture');assert.equal(o.headers['X-Idempotency-Key'],id);
  const b=JSON.parse(o.body);assert.equal(b.transaction_amount,1);assert.equal(b.external_reference,valid.external_reference);assert.equal(b.notification_url,'https://pitacco.com.br/api/integrations/webhooks/mercado-pago/production');assert.equal(b.payment_method_id,'pix');assert.equal('application_fee' in b,false);assert.equal('marketplace_fee' in b,false);return Response.json(valid);
 }});
 assert.equal(result.payment_id,'987');assert.equal(result.status,'pending');assert.equal(result.environment,'production');
});
test('read accepts only matching payment, currency, merchant, amount and reference',async()=>{
 const a={...attempt,payment_id:'987'};
 const result=await readProductionPilotPix(context,a,'987',{now,fetcher:async()=>Response.json({...valid,status:'approved'})});assert.equal(result.status,'approved');
 for(const patch of [{collector_id:789},{live_mode:false},{transaction_amount:2},{external_reference:'foreign'},{currency_id:'USD'},{id:988}])await assert.rejects(readProductionPilotPix(context,a,'987',{now,fetcher:async()=>Response.json({...valid,...patch})}),/payment_scope_unconfirmed/);
 await assert.rejects(readProductionPilotPix(context,a,'988',{now,fetcher:()=>assert.fail('foreign payment read')}),/payment_scope_unconfirmed/);
});
test('unknown result does not retry provider operation',async()=>{
 let calls=0;await assert.rejects(createProductionPilotPix(context,attempt,payer,{now,fetcher:async()=>{calls++;throw Error('network')}}),/payment_outcome_unknown/);assert.equal(calls,1);
});

test('unknown outcome recovery searches exact reference and reads matching payment, no POST',async()=>{
 const a={...attempt,dispatch_state:'unknown'};let reads=0;
 const result=await recoverProductionPilotPix(context,a,{now,fetcher:async(url,o)=>{
  assert.equal(o.method,'GET');reads++;
  if(reads===1){assert.equal(new URL(url).searchParams.get('external_reference'),valid.external_reference);return Response.json({paging:{total:1},results:[{id:987}]})}
  assert.equal(url,'https://api.mercadopago.com/v1/payments/987');return Response.json({...valid,status:'approved'});
 }});
 assert.equal(result.status,'approved');assert.equal(reads,2);
 for(const results of [[],[{id:987},{id:988}]])await assert.rejects(recoverProductionPilotPix(context,a,{now,fetcher:async()=>Response.json({paging:{total:results.length},results})}),results.length===0?/payment_not_found/:/payment_outcome_unknown/);
});

test('valid payment without QR is preserved and provider errors are reduced to safe numeric codes',async()=>{
 const result=await createProductionPilotPix(context,attempt,payer,{now,fetcher:async()=>Response.json({...valid,point_of_interaction:null})});
 assert.equal(result.payment_id,'987');assert.equal(result.status,'pending');assert.equal(result.qr_code,undefined);
 await assert.rejects(createProductionPilotPix(context,attempt,payer,{now,fetcher:async()=>Response.json({message:'private diagnostic',cause:[{code:2054,description:'private payer details'}]},{status:400})}),e=>e.message==='provider_http_400_2054');
});
