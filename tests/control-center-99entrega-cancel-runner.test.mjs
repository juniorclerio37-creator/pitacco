import {test} from 'node:test';
import assert from 'node:assert/strict';
import {create99EntregaCancelRunner,create99EntregaCancelReconciler} from '../supabase/functions/_shared/integration-99entrega-cancel-runner.mjs';
const id=n=>'f9200000-0000-0000-0000-'+String(n).padStart(12,'0');
const c={intentId:id(1),reservationId:id(2),accountId:id(3),externalOrderId:'fixture-ext',orderId:'old-id',revision:1,credentialRevision:7,environment:'sandbox',environmentVerified:true};
function fixture({status='waiting',replacement='',current='new-id',errno=0,timeout=false,wrongAccount=false}={}){
 const calls=[];let used=false;
 const run=create99EntregaCancelRunner({getToken:async()=>({accountId:wrongAccount?id(99):c.accountId,environment:'sandbox',environmentVerified:true,credentialRevision:7,accessToken:'fixture-token'}),rpc:async(name,p)=>{
  if(name.endsWith('_context'))return c;
  if(name.endsWith('_begin')){if(used)throw Error('already_consumed');used=true;assert.equal(p.p_preflight.orderId,current);return {...c,state:'sending',permitId:id(4),observedOrderId:current};}
  if(name.endsWith('_finish'))return {committed:true,state:p.p_state,allowNewDispatch:false};
  throw Error('unexpected_rpc');
 },fetcher:async(url,o)=>{
  calls.push(o.method);
  if(o.method==='GET'){assert.equal(new URL(url).searchParams.get('external_order_id'),c.externalOrderId);return Response.json({errno:0,data:{external_order_id:c.externalOrderId,order_id:current,new_order_id:replacement,status}});}
  assert.equal(o.method,'POST');assert.equal(url,'https://entrega-api.99app.com/entrega/v1/order/cancel');assert.deepEqual(JSON.parse(o.body),{external_order_id:c.externalOrderId});if(timeout)throw Error('timeout');return Response.json({errno});
 }});
 return {run,calls};
}
test('stable external reference cancels the currently verified replacement only once',async()=>{
 const f=fixture();assert.deepEqual(await f.run(c.intentId),{state:'cancellation_requested',requiresReconciliation:true,allowNewDispatch:false});assert.deepEqual(f.calls,['GET','POST']);
 await assert.rejects(f.run(c.intentId),/already_consumed/);assert.equal(f.calls.filter(x=>x==='POST').length,1);
});
test('unknown replacement, collected package and wrong account never send a cancel',async()=>{
 for(const cfg of [{replacement:'another-id'},{status:'delivering'},{status:'completed'},{status:'closed'},{wrongAccount:true}]){
  const f=fixture(cfg);await assert.rejects(f.run(c.intentId));assert.ok(!f.calls.includes('POST'));
 }
});
test('provider refusal or timeout never authorizes reallocation',async()=>{
 for(const [cfg,state] of [[{errno:4001},'cancellation_rejected'],[{timeout:true},'uncertain']]){
  const f=fixture(cfg);const r=await f.run(c.intentId);assert.equal(r.state,state);assert.equal(r.allowNewDispatch,false);
 }
});

test('read-only cancellation confirmation requires exact current reference and no replacement',async()=>{
 for(const [status,order,replacement,expected] of [['canceled','new-id','','cancellation_observed'],['closed','new-id','','checking'],['finding','new-id','','checking'],['canceled','old-id','','checking'],['canceled','new-id','another-id','checking']]){
  let commits=0;
  const reconcile=create99EntregaCancelReconciler({rpc:async(name,p)=>{
   if(name.endsWith('_context'))return {...c,observedOrderId:'new-id'};
   assert.equal(name,'pitacco_99entrega_test_cancel_reconcile_finish');assert.equal(p.p_evidence.orderId,'new-id');commits++;return {committed:true,state:'cancellation_observed',allowNewDispatch:false};
  },getToken:async()=>({accountId:c.accountId,environment:'sandbox',environmentVerified:true,credentialRevision:7,accessToken:'fixture-token'}),fetcher:async(url,o)=>{
   assert.equal(o.method,'GET');return Response.json({errno:0,data:{external_order_id:c.externalOrderId,order_id:order,new_order_id:replacement,status}});
  }});
  assert.deepEqual(await reconcile(c.intentId),{state:expected,allowNewDispatch:false});assert.equal(commits,expected==='cancellation_observed'?1:0);
 }
});
