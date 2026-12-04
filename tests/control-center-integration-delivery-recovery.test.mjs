import {test} from 'node:test';
import assert from 'node:assert/strict';
import {partnerDeliveryRecovery,partnerDeliveryNotice} from '../supabase/functions/_shared/integration-delivery-recovery.mjs';
const cancelled={verified:true,bindingVerified:true,status:'courier_cancelled',custody:'store',replacement:'searching',allAttemptsClosed:false,chargesResolved:false};
test('provider reassignment retains lock and notifies store',()=>{
 const state=partnerDeliveryRecovery(cancelled);
 assert.equal(state.state,'reassigning');assert.equal(state.allowNewDispatch,false);
 const notice=partnerDeliveryNotice({state:'courier_on_way'},state,{deliveryId:'delivery-1',revision:2});
 assert.equal(notice.dedupeKey,'delivery-1:2:reassigning');assert.match(notice.text,/buscando outro/);
 assert.equal(partnerDeliveryNotice(state,state,{deliveryId:'delivery-1',revision:3}),null);
});
test('after pickup or uncertain custody no new dispatch even if partner closed',()=>{
 for(const custody of ['courier','unknown','delivered']){
  const state=partnerDeliveryRecovery({...cancelled,custody,replacement:'closed',allAttemptsClosed:true,chargesResolved:true});
  assert.equal(state.priority,'urgent');assert.equal(state.allowNewDispatch,false);
 }
});
test('replacement requires independently confirmed closure, custody and financial outcome',()=>{
 const closed={...cancelled,replacement:'closed',allAttemptsClosed:true,chargesResolved:true};
 assert.equal(partnerDeliveryRecovery(closed).allowNewDispatch,true);
 for(const changes of [{verified:false},{bindingVerified:false},{allAttemptsClosed:false},{chargesResolved:false},{replacement:'unknown'},{status:'returning'}]){
  assert.equal(partnerDeliveryRecovery({...closed,...changes}).allowNewDispatch,false);
 }
});
test('assigned and arrived alerts do not authorize another delivery',()=>{
 for(const [status,expected] of [['assigned','courier_on_way'],['arrived','courier_arrived']]){
  const state=partnerDeliveryRecovery({...cancelled,status});
  assert.equal(state.state,expected);assert.equal(state.allowNewDispatch,false);
  assert.ok(partnerDeliveryNotice(null,state,{deliveryId:'delivery-1',revision:1}));
 }
});
