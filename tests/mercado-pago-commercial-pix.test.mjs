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

test('trusted dispatcher persists claim before POST, records QR, and recovery never posts again',async()=>{
 const {sealCredentials}=await import('../supabase/functions/_shared/integration-credential-crypto.mjs');
 const {dispatchCommercialPix}=await import('../supabase/functions/_shared/mercado-pago-commercial-dispatch.mjs');
 const masterKey=new Uint8Array(32).fill(5),keyId='v1',expires_at=new Date(c.expires_at).toISOString();
 const credential={...await sealCredentials({access_token:c.access_token,merchant_user_id:'456',live_mode:'true',expires_at},{provider:'mercado-pago',environment:'production',storeId:store,revision:1},keyId,masterKey),revision:1};
 let claimed=false,recorded=false,posts=0,failRecord=true;
 const deps={masterKey,keyId,now:()=>now,rpc:async(name,p)=>{
  assert.equal(p.p_store,store);assert.equal(p.p_checkout,a.checkout_id);assert.equal(p.p_intent,a.id);
  if(name==='pitacco_mp_commercial_dispatch_scope'){
   if(p.p_claim){if(claimed)return null;claimed=true;}
   return {attempt:{...a,dispatch_state:recorded?'recorded':'claimed',payment_id:recorded?'789':null},credential,expires_at};
  }
  assert.equal(name,'pitacco_mp_commercial_dispatch_record');assert.equal(p.p_amount,4255);assert.equal(p.p_payment,'789');
  if(failRecord){failRecord=false;throw Error('lost db response');}recorded=true;return {payment_id:'789',payment_status:'pending'};
 },fetcher:async(url,o)=>{
  assert.ok(claimed);if(o.method==='POST'){posts++;return Response.json(body);}
  if(new URL(url).pathname.endsWith('/search'))return Response.json({results:[{id:789}],paging:{total:1}});
  return Response.json(body);
 }};
 const input={storeId:store,checkoutId:a.checkout_id,intentId:a.id,payer:{email:'buyer@example.invalid',identification_type:'CPF',identification_number:'12345678909'},action:'create'};
 await assert.rejects(dispatchCommercialPix({...input,payer:{}},deps),{message:'invalid_payer'});assert.equal(claimed,false);
 await assert.rejects(dispatchCommercialPix(input,deps),{message:'lost db response'});assert.equal(posts,1);
 await assert.rejects(dispatchCommercialPix(input,deps),{message:'checkout_intent_not_dispatchable'});
 const recovered=await dispatchCommercialPix({...input,action:'recover'},deps);assert.equal(recovered.qr_code,body.point_of_interaction.transaction_data.qr_code);
 assert.equal(recorded,true);assert.equal(posts,1);
 await dispatchCommercialPix({...input,action:'recover'},deps);assert.equal(posts,1);
});

test('checkout bridge checks capability before dispatch and waits for signed finalization',async()=>{
 const {commercialCheckout}=await import('../supabase/functions/_shared/mercado-pago-commercial-checkout.mjs');
 const cap='a'.repeat(64),input={slug:'fixture-store',checkoutId:a.checkout_id,capability:cap,action:'create',checkout:{p_items:[{}],p_expected_cents:4255,p_store:'wrong'},payer:{email:'buyer@example.invalid',identification_type:'CPF',identification_number:'12345678909'}};
 let state='reserved',pay=null,final='waiting',prepares=0,dispatches=0,receipts=0;
 const deps={enabled:true,now:()=>now,rpc:async(name,args)=>{
  assert.equal(args.p_slug,input.slug);assert.equal(args.p_request,a.checkout_id);if(args.p_capability!==cap)throw Error('forbidden');
  if(name==='pitacco_mp_commercial_prepare_bound'){prepares++;assert.equal(args.p_store,undefined);return {intent_id:a.id,store_id:store,checkout_id:a.checkout_id}}
  assert.equal(name,'pitacco_mp_commercial_client_status');return {intent_id:a.id,store_id:store,checkout_id:a.checkout_id,amount_cents:4255,expires_at:a.expires_at,dispatch_state:state,payment_status:pay,finalization_state:final,order:{payment_status:'paid'}};
 },dispatch:async args=>{dispatches++;assert.equal(args.storeId,store);state='recorded';pay=args.action==='create'?'pending':'approved';return {payment_id:'789',status:pay,amount_cents:4255,expires_at:a.expires_at,qr_code:'fixture',qr_code_base64:'fixture'}},reconcile:async()=>{receipts++;}};
 await assert.rejects(commercialCheckout(input,{...deps,enabled:false}),{message:'commercial_pix_disabled'});assert.equal(prepares,0);
 await assert.rejects(commercialCheckout({...input,capability:'b'.repeat(64),action:'recover'},deps),{message:'forbidden'});assert.equal(dispatches,0);
 const pending=await commercialCheckout(input,deps);assert.equal(pending.qr_code,'fixture');assert.equal(pending.order,undefined);
 await commercialCheckout(input,deps);assert.equal(dispatches,1);
 const approved=await commercialCheckout({...input,action:'recover'},deps);assert.equal(approved.payment_status,'approved');assert.equal(approved.order,undefined);assert.equal(approved.qr_code,undefined);assert.equal(receipts,2);
 final='completed';const complete=await commercialCheckout({...input,action:'status'},deps);assert.equal(complete.order.payment_status,'paid');assert.equal(dispatches,2);
});

test('private checkout relay rejects untrusted calls and never leaks upstream errors',async()=>{
 const {createCommercialCheckoutHandler}=await import('../supabase/functions/integration-mercado-pago-commercial-checkout/handler.mjs');
 const relayKey='k'.repeat(43),input={action:'status',slug:'fixture-store',checkoutId:a.checkout_id,capability:'a'.repeat(64)};
 let calls=0;
 const opts={enabled:false,relayKey,supabaseUrl:'https://supabase.invalid',serviceKey:'service-test',keyId:'v1',masterKey:new Uint8Array(32),checkout:async(i)=>{calls++;assert.deepEqual(i,input);return {finalization_state:'waiting'}}};
 const request=(data=input,key=relayKey,extra={})=>new Request('https://api.pitacco.com.br/functions/v1/integration-mercado-pago-commercial-checkout',{method:'POST',headers:{'content-type':'application/json','x-pitacco-checkout-relay-key':key,...extra},body:JSON.stringify(data)});
 const handler=createCommercialCheckoutHandler(opts);
 assert.equal((await handler(request(input,'wrong'))).status,403);
 assert.equal((await handler(request({...input,action:'create',checkout:{},payer:{}}))).status,503);
 assert.equal((await handler(request({...input,other:'x'}))).status,400);
 assert.equal((await handler(request(input,relayKey,{'content-length':'32769'}))).status,413);
 assert.equal((await handler(request({...input,slug:'x'.repeat(33000)}))).status,413);
 assert.equal(calls,0);
 const r=await handler(request());assert.equal(r.status,200);assert.equal(r.headers.get('cache-control'),'no-store');assert.equal(calls,1);
 const rejected=await createCommercialCheckoutHandler({...opts,checkout:async()=>{throw Error('private credential detail')}})(request());
 assert.equal(rejected.status,409);assert.deepEqual(await rejected.json(),{error:'checkout_unconfirmed'});
});
