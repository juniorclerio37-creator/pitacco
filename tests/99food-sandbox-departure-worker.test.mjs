import test from 'node:test';
import assert from 'node:assert/strict';
import {processDepartureIntent as run} from '../supabase/functions/_shared/99food-sandbox-departure-worker.mjs';
const id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0');
const pilotScope={environment:'sandbox',storeId:id(1),appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',revision:3};
const intent={id:id(2),store_id:id(1),order_id:id(3),delivery_id:id(4),actor_id:id(5),external_order_id:'5764708296451753449'};
test('disabled and production never claim',async()=>{
 let calls=0;const deps={pilotScope,query:async()=>{calls++;return{rows:[]}},createAdapter:async()=>{}};
 await assert.rejects(run(deps),/departure_worker_disabled/);
 await assert.rejects(run({...deps,enabled:true,pilotScope:{...pilotScope,environment:'production'}}),/departure_worker_disabled/);
 assert.equal(calls,0);
});
test('empty queue does not create adapter',async()=>{
 assert.deepEqual(await run({enabled:true,pilotScope,query:async()=>({rows:[{intent:null}]}),createAdapter:async()=>{throw Error('unexpected')}}),{status:'idle'});
});
test('scope mismatch blocks adapter',async()=>{
 let calls=0;await assert.rejects(run({enabled:true,pilotScope,query:async()=>({rows:[{intent:{...intent,store_id:id(99)}}]}),createAdapter:async()=>{calls++}}),/departure_intent_scope/);
 assert.equal(calls,0);
});
test('adapter failure preserves claim; no requeue or resend',async()=>{
 const calls=[];const result=await run({enabled:true,pilotScope,query:async(s,p)=>{calls.push(s);assert.deepEqual(p,[pilotScope.storeId]);return{rows:[{intent}]}},createAdapter:async({scope,intent:i})=>{assert.equal(scope.orderId,intent.external_order_id);assert.equal(i.id,intent.id);throw Error('uncertain')}});
 assert.equal(result.status,'reconciliation_required');assert.equal(calls.length,1);
});

test('known pre-send credential failure requeues only through private SQL guard',async()=>{
 const calls=[];const result=await run({enabled:true,pilotScope,query:async(s,p)=>{calls.push(s);if(s.includes('food99_claim_departure'))return{rows:[{intent}]};assert.match(s,/food99_retry_unsent_departure/);assert.deepEqual(p,[intent.id]);return{rows:[{ok:true}]};},createAdapter:async()=>{throw Error('token_expired')}});
 assert.equal(result.status,'queued_retry');assert.equal(calls.length,2);
});
