import test from 'node:test';
import assert from 'node:assert/strict';
import {runCycle,inspectParallel} from '../scripts/99food-sandbox-cycle.mjs';
function fixture(over={},after={}){
 const calls=[];
 const base={intake:{pilot:true,receiver:true,blocked:'false',plan_access:'ready',printer:false,print_routes:false,push_devices:false,token_seconds:600,reservations:0},worker:{pilot:1,push_devices:0,print_routes:0,review:0}};
 const state=(changes)=>({...base,intake:{...base.intake,...changes.intake},worker:{...base.worker,...changes.worker}});
 let checks=0;
 return {calls,deps:{inspect:async()=>{calls.push('inspect');return state(checks++===0?over:after)},legacyInactive:async()=>true,intake:async()=>{calls.push('intake');return '99FOOD_INTAKE_RESULT admitted'},prepare:async()=>{calls.push('prepare');return '99FOOD_RESULTADO confirmed'},renew:async()=>{calls.push('renew')}}};
}
test('read-only preflight never processes orders or renews token',async()=>{const x=fixture();assert.equal((await runCycle(x.deps)).status,'check');assert.deepEqual(x.calls,['inspect'])});
test('fresh authenticated intake and auto acceptance occur in the same serial cycle',async()=>{const x=fixture();assert.equal((await runCycle(x.deps,'once')).status,'cycle');assert.deepEqual(x.calls,['inspect','intake','inspect','prepare'])});
test('active legacy timer, disabled receiver or physical devices block cycle',async()=>{for(const settings of [{receiver:false},{printer:true},{}]){const x=fixture({intake:settings});if(!Object.keys(settings).length)x.deps.legacyInactive=async()=>false;assert.equal((await runCycle(x.deps,'once')).status,'blocked');assert.deepEqual(x.calls,['inspect'])}});
test('active token lease is preserved and no work is sent',async()=>{const x=fixture({intake:{reservations:2}});assert.equal((await runCycle(x.deps,'once')).status,'waiting_lease');assert.deepEqual(x.calls,['inspect'])});
test('short token schedules renewal alone',async()=>{const x=fixture({intake:{token_seconds:90}});assert.equal((await runCycle(x.deps,'once')).status,'renewal_cycle');assert.deepEqual(x.calls,['inspect','renew'])});
test('second scope check prevents merchant action after lease or review appears',async()=>{for(const after of [{intake:{reservations:2}},{worker:{review:1}},{intake:{receiver:false}}]){const x=fixture({},after);assert.equal((await runCycle(x.deps,'once')).status,'intake_only');assert.deepEqual(x.calls,['inspect','intake','inspect'])}});
test('uncertain intake does not proceed to merchant action',async()=>{const x=fixture();x.deps.intake=async()=>{throw Error('child_unconfirmed')};await assert.rejects(runCycle(x.deps,'once'),/child_unconfirmed/);assert.deepEqual(x.calls,['inspect'])});

test('a completed token cooldown does not block order traffic',async()=>{const x=fixture({intake:{reservations:0,auth_reservations:2,token_seconds:700}},{intake:{reservations:0,auth_reservations:2,token_seconds:690}});assert.equal((await runCycle(x.deps,'once')).status,'cycle');assert.deepEqual(x.calls,['inspect','intake','inspect','prepare'])});
test('short token during completed cooldown does not repeat authentication',async()=>{const x=fixture({intake:{reservations:0,auth_reservations:2,token_seconds:50}});assert.equal((await runCycle(x.deps,'once')).status,'waiting_auth_cooldown');assert.deepEqual(x.calls,['inspect'])});

test('renewal starts before expiry at ten-minute margin',async()=>{const x=fixture({intake:{token_seconds:590}});assert.equal((await runCycle(x.deps,'once')).status,'renewal_cycle');assert.deepEqual(x.calls,['inspect','renew'])});
test('confirmed cooldown permits order work above minimum despite preventive margin',async()=>{const x=fixture({intake:{token_seconds:450,auth_reservations:2}},{intake:{token_seconds:440,auth_reservations:2}});assert.equal((await runCycle(x.deps,'once')).status,'cycle');assert.deepEqual(x.calls,['inspect','intake','inspect','prepare'])});

test('received orders and merchant actions take priority over nonurgent renewal',async()=>{
 for(const over of [{intake:{token_seconds:550,pending_events:1}},{intake:{token_seconds:550},worker:{queued:1}}]){
  const x=fixture(over);
  assert.equal((await runCycle(x.deps,'once')).status,'cycle');
  assert.deepEqual(x.calls,['inspect','intake','inspect','prepare']);
 }
});
test('urgent renewal retains priority before minimum safe work budget',async()=>{
 const x=fixture({intake:{token_seconds:359,pending_events:1},worker:{queued:1}});
 assert.equal((await runCycle(x.deps,'once')).status,'renewal_cycle');
 assert.deepEqual(x.calls,['inspect','renew']);
});

test('newly admitted order gets acceptance attempt before unrelated periodic reconciliation',async()=>{
 const x=fixture();x.deps.reconcile=async()=>{x.calls.push('reconcile');return 'idle'};
 await runCycle(x.deps,'once');
 assert.deepEqual(x.calls,['inspect','intake','inspect','prepare','reconcile']);
});
test('uncertain earlier action retains reconciliation priority',async()=>{
 const x=fixture({worker:{review:1,queued:1}},{worker:{review:1,queued:1}});
 x.deps.reconcile=async()=>{x.calls.push('reconcile');return 'idle'};
 assert.equal((await runCycle(x.deps,'once')).status,'intake_only');
 assert.deepEqual(x.calls,['inspect','intake','reconcile','inspect']);
});

test('independent queued actions continue only when SQL order isolation is verified',async()=>{
 const x=fixture({worker:{review:1,queued:1,order_isolation:true}},{worker:{review:1,queued:1,order_isolation:true}});
 x.deps.reconcile=async()=>{x.calls.push('reconcile');return 'idle'};
 assert.equal((await runCycle(x.deps,'once')).status,'cycle');
 assert.deepEqual(x.calls,['inspect','intake','inspect','prepare','reconcile']);
});
test('disappearing SQL isolation blocks further merchant actions',async()=>{
 const x=fixture({worker:{review:1,queued:1,order_isolation:true}},{worker:{review:1,queued:1,order_isolation:false}});
 assert.equal((await runCycle(x.deps,'once')).status,'intake_only');
 assert.deepEqual(x.calls,['inspect','intake','inspect']);
});

test('independent renewal scheduling returns without waiting for provider issuance',async()=>{
 const x=fixture({intake:{token_seconds:590}});
 x.deps.renew=async()=>{x.calls.push('schedule');return '99FOOD_TOKEN_UPKEEP scheduled';};
 assert.deepEqual(await runCycle(x.deps,'once'),{status:'renewal_cycle',renewal:'99FOOD_TOKEN_UPKEEP scheduled'});
 assert.deepEqual(x.calls,['inspect','schedule']);
});
test('old cache verified in current auth lease permits processing while upkeep is running',async()=>{
 const x=fixture({intake:{token_seconds:450,auth_reservations:2,reservations:0,pending_events:1}},
 {intake:{token_seconds:440,auth_reservations:2,reservations:0}});
 assert.equal((await runCycle(x.deps,'once')).status,'cycle');
 assert.deepEqual(x.calls,['inspect','intake','inspect','prepare']);
});

test('queued merchant step skips empty intake but retains fresh scope and reconciliation',async()=>{
 const x=fixture({intake:{pending_events:0},worker:{queued:1}},{intake:{pending_events:0}});
 x.deps.reconcile=async()=>{x.calls.push('reconcile');return 'idle'};
 assert.equal((await runCycle(x.deps,'once')).status,'cycle');
 assert.deepEqual(x.calls,['inspect','inspect','prepare','reconcile']);
});
test('queued step fast path refuses new lease, disabled receiver and unisolated review',async()=>{
 for(const after of [{intake:{reservations:2}},{intake:{receiver:false}},{worker:{review:1}}]){
  const x=fixture({intake:{pending_events:0},worker:{queued:1}},after);
  assert.equal((await runCycle(x.deps,'once')).status,'intake_only');
  assert.deepEqual(x.calls,['inspect','inspect']);
 }
});
test('new incoming events still run normal intake before merchant action',async()=>{
 const x=fixture({intake:{pending_events:1},worker:{queued:1}});
 await runCycle(x.deps,'once');
 assert.deepEqual(x.calls,['inspect','intake','inspect','prepare']);
});

test('read-only preflights start together and retain their distinct results',async()=>{
 const pending=[];
 const p=inspectParallel((name,marker)=>new Promise(resolve=>pending.push({name,marker,resolve})));
 assert.equal(pending.length,2);
 assert.equal(pending[0].marker,'99FOOD_INTAKE_PREFLIGHT');
 assert.equal(pending[1].marker,'99FOOD_PREFLIGHT');
 pending[1].resolve({pilot:1});pending[0].resolve({pilot:true});
 assert.deepEqual(await p,{intake:{pilot:true},worker:{pilot:1}});
});
test('any failed preflight blocks combined inspection',async()=>{
 await assert.rejects(inspectParallel(async(name)=>{if(name.includes('worker'))throw Error('preflight_unconfirmed');return {pilot:true}}),/preflight_unconfirmed/);
});
