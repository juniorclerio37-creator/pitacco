import {test} from 'node:test';
import assert from 'node:assert/strict';
import {build99EntregaTestDispatch,dispatchFingerprint,dispatch99EntregaTest} from '../supabase/functions/_shared/integration-99entrega-dispatch.mjs';
const reservation='f8200000-0000-0000-0000-000000000001',account='f8200000-0000-0000-0000-000000000002';
const place={address:{street:'Rua teste',number:'1',neighborhood:'Teste',city:'Osasco',state:'SP',cep:'06053-020'},name:'Teste',phone:'00000000000',note:''};
const ctx={accountId:account,environment:'sandbox',environmentVerified:true,testFixture:true,externalOrderId:'fixture-external',estimateId:'fixture-estimate',vehicle:'moto',pickup:place,dropoff:place,postalKey:'CEP',weight:'1kg',confirmedFeeCents:800,accessToken:'fixture-token'};
async function claim(){return {reservation,state:'sending',accountId:account,externalOrderId:ctx.externalOrderId,estimateId:ctx.estimateId,fingerprint:await dispatchFingerprint(build99EntregaTestDispatch(ctx)),feeCents:800};}
test('one confirmed reserved request submits only to official endpoint',async()=>{
 let calls=0;
 const result=await dispatch99EntregaTest(ctx,{reservationId:reservation,begin:claim,finish:async(id,ref)=>{assert.equal(id,reservation);assert.equal(ref,'fixture-provider');return {state:'submitted'}},fetcher:async(url,options)=>{
  calls++;assert.equal(url,'https://entrega-api.99app.com/entrega/v1/order/create');assert.equal(options.redirect,'error');const b=JSON.parse(options.body);assert.equal(b.estimate_id,ctx.estimateId);assert.equal(b.need_pickup_code,true);assert.equal(b.need_dropoff_code,true);
  return Response.json({errno:0,data:{order_id:'fixture-provider',external_order_id:ctx.externalOrderId}});
 }});assert.equal(calls,1);assert.deepEqual(result,{state:'submitted'});
});
test('ambiguous provider response preserves lock and is never retried',async()=>{
 let calls=0;
 const r=await dispatch99EntregaTest(ctx,{reservationId:reservation,begin:claim,finish:async(id,ref)=>{assert.equal(ref,null);return {state:'uncertain'}},fetcher:async()=>{calls++;throw Error('timeout')}});
 assert.equal(calls,1);assert.equal(r.state,'uncertain');
});
test('changed price or fixture, unverified environment and duplicate claim prevent network calls',async()=>{
 let calls=0;const opts={reservationId:reservation,begin:claim,finish:async()=>{throw Error('unexpected finish')},fetcher:async()=>{calls++}};
 await assert.rejects(dispatch99EntregaTest({...ctx,confirmedFeeCents:900},opts),/reservation_mismatch/);
 await assert.rejects(dispatch99EntregaTest({...ctx,environment:'production'},opts),/unverified_context/);
 await assert.rejects(dispatch99EntregaTest({...ctx,pickup:{...place,name:'changed'}},opts),/reservation_mismatch/);
 await assert.rejects(dispatch99EntregaTest(ctx,{...opts,begin:async()=>{throw Error('duplicate')}}),/duplicate/);
 assert.equal(calls,0);
});
