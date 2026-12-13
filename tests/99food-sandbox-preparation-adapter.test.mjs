import test from 'node:test';
import assert from 'node:assert/strict';
import {createCipheriv,hkdfSync} from 'node:crypto';
import {createSandboxPreparationAdapter} from '../supabase/functions/_shared/99food-sandbox-preparation-adapter.mjs';
import {executeSandboxAction} from '../supabase/functions/_shared/99food-sandbox-action-executor.mjs';
import {sandboxRequestId} from '../supabase/functions/_shared/99food-sandbox-admission-plan.mjs';
const scope={environment:'sandbox',storeId:'11111111-1111-4111-8111-111111111111',appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',orderId:'5764708296451753449',revision:3};
const localId='22222222-2222-4222-8222-222222222222',actorId='33333333-3333-4333-8333-333333333333',jid='44444444-4444-4444-8444-444444444444';
const master=Buffer.alloc(32,3),expiration=Math.floor(Date.now()/1000)+600;
const key=Buffer.from(hkdfSync('sha256',master,'pitacco-99food-v1','sandbox-credential-v1',32));
const iv=Buffer.alloc(12,2),c=createCipheriv('aes-256-gcm',key,iv);
c.setAAD(Buffer.from(JSON.stringify(['99food','sandbox',scope.storeId,scope.appId,scope.appShopId,scope.revision,'auth-token',String(expiration)])));
const cipher=Buffer.concat([iv,c.update('synthetic-token'),c.final(),c.getAuthTag()]).toString('base64url');
const local={id:localId,store_id:scope.storeId,source:'99food',request_id:sandboxRequestId(scope),status:'accepted',preparation_status:'preparing',receipt:{is_test:true,test:true,provider_sandbox:true,environment:'sandbox',external_order_id:scope.orderId,logistics:'loja',provider_status:200}};
function fixture(over={}){
 const calls=[],http=[];let status=200;const account={store_id:scope.storeId,app_id:scope.appId,shop_id:scope.shopId,app_shop_id:scope.appShopId,revision:3,token_cipher:cipher,expiration_raw:expiration};
 const query=async(s,p)=>{calls.push({s,p});if(s.includes('token_cache'))return{rows:[account]};if(s.includes('FROM public.orders'))return{rows:[local]};if(s.includes('food99_reserve_action'))return{rows:[{id:jid}]};if(s.includes('food99_record_action')||s.includes('food99_commit_preparation'))return{rows:[{ok:true}]};throw Error('unexpected_sql')};
 const fetchImpl=async(u,o)=>{http.push({u,o});if(o.method==='POST'){status=400;return new Response('{"errno":0,"data":true}')}return new Response(JSON.stringify({errno:0,data:{order_id:scope.orderId,shop:{shop_id:scope.shopId,app_shop_id:scope.appShopId},is_test:1,status,delivery_type:2,fulfillment_mode:0,pay_method:2,pay_channel:153,order_items:[]}}))};
 const opts={query,pilotScope:scope,enabled:true,getMasterKey:async()=>master.toString('base64'),authorize:async()=>true,legacyJournalExists:async()=>false,fetchImpl,...over};
 return{adapter:createSandboxPreparationAdapter(opts),opts,calls,http,account};
}
const request={scope,localId,actorId,action:'ready'};
test('ready passes through token decryption, reservation, official status and journal commit',async()=>{const x=fixture();assert.deepEqual(await executeSandboxAction(request,x.adapter),{status:'confirmed',providerStatus:400});assert.equal(x.http.filter(x=>x.o.method==='POST').length,1);assert.equal(x.http[0].u.searchParams.get('auth_token'),'synthetic-token');assert.ok(x.calls.some(x=>x.s.includes('food99_record_action')&&x.p[2]===0));assert.ok(x.calls.some(x=>x.s.includes('food99_commit_preparation')&&x.p[1]===400));assert.ok(!JSON.stringify(x.calls).includes('synthetic-token'))});
test('old file reservation prevents sending again',async()=>{const x=fixture({legacyJournalExists:async()=>true});assert.equal((await executeSandboxAction(request,x.adapter)).status,'reconciliation_required');assert.equal(x.http.filter(x=>x.o.method==='POST').length,0)});
test('unauthorized actor fails before queries',async()=>{const x=fixture({authorize:async()=>false});await assert.rejects(executeSandboxAction(request,x.adapter),/not_authorized/);assert.equal(x.calls.length,0)});
test('another credential scope cannot read vault',async()=>{const x=fixture();await assert.rejects(executeSandboxAction({...request,scope:{...scope,storeId:localId}},x.adapter),/pilot_scope_mismatch/);assert.equal(x.calls.length,0)});
test('wrong key fails closed before HTTP',async()=>{const x=fixture({getMasterKey:async()=>Buffer.alloc(32,8).toString('base64')});await assert.rejects(executeSandboxAction(request,x.adapter),/token_decryption_failed/);assert.equal(x.http.length,0)});
test('disabled worker rejects initialization',()=>{const x=fixture();assert.throws(()=>createSandboxPreparationAdapter({...x.opts,enabled:false}),/worker_disabled/)});
test('courier completion not enabled by preparation adapter',async()=>{const x=fixture();await assert.rejects(executeSandboxAction({...request,action:'verify_code',code:'0173'},x.adapter),/not_authorized/);assert.equal(x.calls.length,0)});

import {processPreparationRequest} from '../supabase/functions/_shared/99food-sandbox-preparation-worker.mjs';
function workerFixture(over={}){
 const x=fixture(over),q=x.opts.query,states=[];
 const query=async(s,p)=>{
  if(s.includes('food99_claim_preparation'))return {rows:[{request:{id:jid,store_id:scope.storeId,order_id:localId,actor_id:actorId,action:'ready'}}]};
  if(s.includes('AS external_id FROM public.orders'))return {rows:[{external_id:scope.orderId}]};
  if(s.includes('food99_retry_unsent_preparation')){states.push('retry');return {rows:[{ok:true}]};}
  if(s.includes('food99_finish_preparation')){states.push(p[1]);return {rows:[{ok:true}]};}
  return q(s,p);
 };
 return {...x,states,deps:{...x.opts,query}};
}
test('worker automatically requeues transient pre-send token/read failures',async()=>{
 for(const msg of ['sandbox_account_or_token_unavailable','provider_detail_unavailable','token_expired']){
  const x=workerFixture({query:async()=>{throw Error(msg)}});
  assert.deepEqual(await processPreparationRequest(x.deps),{status:'queued_retry'});
  assert.deepEqual(x.states,['retry']);assert.equal(x.http.length,0);
 }
});
test('worker never requeues uncertain POST or unknown preflight error',async()=>{
 const x=workerFixture({fetchImpl:async(u,o)=>{
  if(o.method==='POST')throw Error('provider_action_unconfirmed');
  return new Response(JSON.stringify({errno:0,data:{order_id:scope.orderId,shop:{shop_id:scope.shopId,app_shop_id:scope.appShopId},is_test:1,status:200,delivery_type:2,fulfillment_mode:0,pay_method:2,pay_channel:153,order_items:[]}}));
 }});
 assert.deepEqual(await processPreparationRequest(x.deps),{status:'review'});assert.deepEqual(x.states,['review']);
 const y=workerFixture({query:async()=>{throw Error('unknown')}});
 assert.deepEqual(await processPreparationRequest(y.deps),{status:'review'});assert.deepEqual(y.states,['review']);
});

test('worker requeues an exact atomic token guard rejection and never sends POST',async()=>{
 const base=fixture(),x=workerFixture({query:async(s,p)=>{
  if(s.includes('food99_reserve_action')){
   const e=Error('99FOOD_TOKEN_UNAVAILABLE');e.code='55000';throw e;
  }
  return base.opts.query(s,p);
 }});
 assert.deepEqual(await processPreparationRequest(x.deps),{status:'queued_retry'});
 assert.deepEqual(x.states,['retry']);assert.equal(x.http.filter(v=>v.o.method==='POST').length,0);
});
test('worker leaves an ambiguous database reservation failure for reconciliation',async()=>{
 const base=fixture(),x=workerFixture({query:async(s,p)=>{
  if(s.includes('food99_reserve_action'))throw Error('database_unavailable');
  return base.opts.query(s,p);
 }});
 assert.deepEqual(await processPreparationRequest(x.deps),{status:'review'});
 assert.deepEqual(x.states,['review']);assert.equal(x.http.filter(v=>v.o.method==='POST').length,0);
});

test('explicit local ready pilot sends official Ready and commits ACK with GET 200 or official 400',async()=>{
 for(const after of [200,400]){
  const http=[];let sent=false;
  const x=workerFixture({fetchImpl:async(u,o)=>{
   http.push({u,o});if(o.method==='POST'){sent=true;return new Response('{"errno":0,"data":{}}')}
   return new Response(JSON.stringify({errno:0,data:{order_id:scope.orderId,shop:{shop_id:scope.shopId,app_shop_id:scope.appShopId},is_test:1,status:sent?after:200,delivery_type:2,fulfillment_mode:0,pay_method:2,pay_channel:153,order_items:[]}}));
  }}),q=x.deps.query,calls=[];
  const query=async(s,p)=>{calls.push({s,p});if(s.includes('food99_departure_pilots'))return {rows:[{enabled:true}]};if(s.includes('food99_commit_local_ready'))return {rows:[{ok:true}]};return q(s,p)};
  assert.deepEqual(await processPreparationRequest({...x.deps,query,localReadinessEnabled:true}),{status:'confirmed'});
  assert.equal(http.filter(v=>v.o.method==='POST').length,1);
  assert.equal(http.filter(v=>v.o.method==='GET').length,2);
  assert.equal(calls.filter(v=>v.s.includes('food99_commit_local_ready')).length,after===200?1:0);
  assert.equal(calls.filter(v=>v.s.includes('food99_commit_preparation')).length,after===400?1:0);
  assert.deepEqual(x.states,after===200?[]:['confirmed']);
 }
});
test('disabled local ready pilot preserves old behavior without accessing the new tables',async()=>{
 const x=workerFixture(),q=x.deps.query;
 const query=async(s,p)=>{assert.ok(!s.includes('food99_departure_pilots'));return q(s,p)};
 assert.deepEqual(await processPreparationRequest({...x.deps,query}),{status:'confirmed'});
 assert.equal(x.http.filter(v=>v.o.method==='POST').length,1);
});
