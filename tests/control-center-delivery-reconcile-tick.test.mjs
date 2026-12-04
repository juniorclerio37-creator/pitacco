import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createReconciliationTick} from '../supabase/functions/integration-delivery-sandbox-reconcile/handler.mjs';
const key='a'.repeat(43),url='https://db.example.invalid/functions/v1/integration-delivery-sandbox-reconcile';
const req=(opts={})=>new Request(url,{method:'POST',headers:{'x-pitacco-reconcile-key':key},...opts});
test('disabled, invalid key, wrong method and payload never claim work',async()=>{
 let calls=0;const reconcileOne=async()=>{calls++;return {state:'idle'}};
 const disabled=createReconciliationTick({enabled:false,schedulerKey:key,reconcileOne});
 assert.equal((await disabled(req())).status,503);
 const tick=createReconciliationTick({enabled:true,schedulerKey:key,reconcileOne});
 assert.equal((await tick(req({headers:{'x-pitacco-reconcile-key':'b'.repeat(43)}}))).status,403);
 assert.equal((await tick(req({method:'GET'}))).status,405);
 assert.equal((await tick(req({body:'{}'}))).status,400);
 assert.equal(calls,0);
});
test('one authorized invocation performs exactly one reconciliation and strips sensitive fields',async()=>{
 let calls=0;const tick=createReconciliationTick({enabled:true,schedulerKey:key,reconcileOne:async()=>{calls++;return {state:'reconciled',private:'not exposed'}}});
 const r=await tick(req());assert.equal(r.status,200);assert.deepEqual(await r.json(),{state:'reconciled'});assert.equal(calls,1);
});
test('errors do not leak provider or RPC internals',async()=>{
 const tick=createReconciliationTick({enabled:true,schedulerKey:key,reconcileOne:async()=>{throw Error('private credential')}});
 const r=await tick(req());assert.equal(r.status,503);assert.deepEqual(await r.json(),{state:'unconfirmed'});
});
