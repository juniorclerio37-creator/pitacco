import {test} from 'node:test';
import assert from 'node:assert/strict';
import {reconcile99EntregaEvent,query99EntregaDelivery} from '../supabase/functions/_shared/integration-99entrega-reconciliation.mjs';
const binding={accountId:'account-a',environment:'sandbox',environmentVerified:true,externalOrderId:'pitacco-test-1',orderId:'99-test-1',status:'waiting'};
const event={accountId:binding.accountId,orderId:binding.orderId,externalOrderId:binding.externalOrderId,event:'OrderCompleted'};
const getToken=async()=>({accessToken:'fixture-token'});
const response=(overrides={})=>Response.json({errno:0,data:{order_id:binding.orderId,new_order_id:'',external_order_id:binding.externalOrderId,status:'delivering',driver_info:{phone:'private'},verify_info:{dropoff_verify_code:'9999'},...overrides}});
test('signed event only triggers authoritative read; it cannot dictate delivery status',async()=>{
 const result=await reconcile99EntregaEvent(event,binding,{getToken,fetcher:async(url,options)=>{
  assert.equal(url,'https://entrega-api.99app.com/entrega/v1/order/detail?external_order_id=pitacco-test-1');
  assert.equal(options.method,'GET');assert.equal(options.redirect,'error');
  return response();
 }});
 assert.deepEqual(result,{state:'reconciled',externalOrderId:'pitacco-test-1',orderId:'99-test-1',status:'delivering'});
});
test('unbound and unverified events cannot call the provider',async()=>{
 let calls=0;const opts={getToken:async()=>{calls++;return getToken()}};
 for(const b of [{...binding,accountId:'other'},{...binding,environment:'production'},{...binding,environmentVerified:false}]){
  await assert.rejects(reconcile99EntregaEvent(event,b,opts),/unbound_event/);
 }
 await assert.rejects(reconcile99EntregaEvent({...event,externalOrderId:'other'},binding,opts),/binding_mismatch/);
 await assert.rejects(reconcile99EntregaEvent({...event,orderId:'other'},binding,opts),/binding_mismatch/);
 assert.equal(calls,0);
});
test('replacement, terminal conflict and status regression require attention',async()=>{
 const replacement=await reconcile99EntregaEvent(event,binding,{getToken,fetcher:async()=>response({new_order_id:'new-driver-order',status:'canceled'})});
 assert.equal(replacement.reason,'replacement_requires_confirmation');
 const terminal=await reconcile99EntregaEvent(event,{...binding,status:'completed'},{getToken,fetcher:async()=>response()});
 assert.equal(terminal.reason,'terminal_conflict');
 const regression=await reconcile99EntregaEvent(event,binding,{getToken,fetcher:async()=>response({status:'finding'})});
 assert.equal(regression.reason,'status_regression');
});
test('different external reference and malformed upstream response fail closed',async()=>{
 const context={externalOrderId:binding.externalOrderId,accessToken:'fixture-token',environment:'sandbox',environmentVerified:true};
 for(const overrides of [{external_order_id:'another-order'},{status:'unknown'},{new_order_id:null}]){
  await assert.rejects(query99EntregaDelivery(context,{fetcher:async()=>response(overrides)}),/invalid_response/);
 }
 await assert.rejects(query99EntregaDelivery(context,{fetcher:async()=>new Response(null,{status:401})}),/authentication_rejected/);
});
