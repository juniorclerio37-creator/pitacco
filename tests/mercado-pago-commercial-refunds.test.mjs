import test from 'node:test';
import assert from 'node:assert/strict';
import {sealCredentials} from '../supabase/functions/_shared/integration-credential-crypto.mjs';
import {runCommercialRefund} from '../supabase/functions/_shared/mercado-pago-commercial-refund-worker.mjs';
import {createRefundTick} from '../supabase/functions/integration-mercado-pago-commercial-refund/handler.mjs';

const id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0');
const now=Date.parse('2026-12-06T16:10:00Z');
const updated=new Date(now).toISOString(),expires=new Date(now+3600000).toISOString();
const masterKey=new Uint8Array(32).fill(23),keyId='test';
const attempt={
 id:id(1),checkout_id:id(2),store_id:id(3),payment_id:'12345',
 merchant_user_id:'9988',amount_cents:800,currency:'BRL',authorized:true
};
const envelope={revision:1,...await sealCredentials({
 access_token:'APP_USR-fake',merchant_user_id:'9988',live_mode:'true',expires_at:expires
},{provider:'mercado-pago',environment:'production',storeId:id(3),revision:1},keyId,masterKey)};
const approved={
 id:12345,collector_id:9988,live_mode:true,external_reference:'pitacco-mp-checkout-'+id(1),
 payment_method_id:'pix',currency_id:'BRL',transaction_amount:8,transaction_amount_refunded:0,
 status:'approved',date_last_updated:updated
};
const refunded={...approved,status:'refunded',transaction_amount_refunded:8};
const refund={id:654,payment_id:12345,amount:8,status:'approved'};

function harness({payment=approved,prior=[],submit=()=>Response.json(refund),permit=true}={}){
 let state='queued',leased=false,dispatches=0;
 const outcomes=[];
 const rpc=async(name,args)=>{
  switch(name){
   case 'pitacco_mp_commercial_refund_claim':
    if(leased||!['queued','processing'].includes(state))return null;
    leased=true;
    return {id:id(4),lease:id(5),state,may_submit:state==='queued',attempt,
     credential:envelope,expires_at:expires};
   case 'pitacco_mp_commercial_refund_begin':
    assert.equal(state,'queued');
    if(!permit)return false;
    state='processing';
    return true;
   case 'pitacco_mp_commercial_refund_finish':
    outcomes.push(args);
    state=args.p_state;
    leased=false;
    return true;
   default: throw Error(name);
  }
 };
 const fetcher=async(url,opts)=>{
  assert.equal(new URL(url).origin,'https://api.mercadopago.com');
  assert.equal(opts.headers.authorization,'Bearer APP_USR-fake');
  assert.equal(opts.redirect,'error');
  if(url.endsWith('/12345')){
   return Response.json(payment);
  }
  assert.ok(url.endsWith('/12345/refunds'));
  assert.equal(opts.headers['X-Render-In-Process-Refunds'],'true');
  if(opts.method==='GET')return Response.json(prior);
  assert.equal(state,'processing');
  assert.equal(opts.headers['X-Idempotency-Key'],id(4));
  assert.deepEqual(JSON.parse(opts.body),{});
  dispatches++;
  return submit({update:next=>{payment=next},setPrior:next=>{prior=next}});
 };
 return {tick:()=>runCommercialRefund({rpc,keyId,masterKey,fetcher,now:()=>now}),
  outcomes,dispatches:()=>dispatches,update:next=>{payment=next}};
}

test('concurrent and repeated workers submit once, then confirm from GET',async()=>{
 const h=harness({submit:({update})=>{update(refunded);return Response.json(refund)}});
 assert.deepEqual((await Promise.all([h.tick(),h.tick()])).sort(),['idle','recorded']);
 assert.equal(await h.tick(),'idle');
 assert.equal(h.dispatches(),1);
 assert.equal(h.outcomes[0].p_state,'refunded');
 assert.equal(h.outcomes[0].p_provider_updated_at,updated);
});

test('timeout and duplicate transport responses reconcile without another POST',async()=>{
 for(const submit of [()=>{throw Error('timeout')},()=>new Response(null,{status:409})]){
  const h=harness({submit});
  await h.tick(); await h.tick();
  assert.deepEqual(h.outcomes.map(x=>x.p_state),['processing','processing']);
  h.update(refunded);
  await h.tick();
  assert.equal(h.outcomes.at(-1).p_state,'refunded');
  assert.equal(h.dispatches(),1);
 }
});

test('unconfirmed POST, including HTTP 400 contingency, cannot mark payment refunded',async()=>{
 for(const submit of [
  ()=>Response.json({...refund,status:'in_process'},{status:201}),
  ()=>Response.json({message:'contingency'},{status:400}),
  ()=>Response.json(refund)
 ]){
  const h=harness({submit});
  await h.tick();
  assert.equal(h.outcomes[0].p_state,'processing');
  assert.equal(h.outcomes[0].p_provider_updated_at,null);
 }
});

test('prior full and partial refunds and in-flight external refunds never trigger POST',async()=>{
 for(const [payment,prior,state,reason] of [
  [refunded,[],'refunded','confirmed'],
  [{...approved,transaction_amount_refunded:2},[{...refund,amount:2}],'review_required','prior_partial_refund'],
  [approved,[{...refund,status:'in_process'}],'queued','provider_processing'],
  [{...refunded,transaction_amount_refunded:2},[],'review_required','payment_mismatch']
 ]){
  const h=harness({payment,prior});
  await h.tick();
  assert.equal(h.dispatches(),0);
  assert.equal(h.outcomes[0].p_state,state);
  assert.equal(h.outcomes[0].p_reason,reason);
 }
});

test('manual refund racing the POST is recognized by read-back even after a duplicate refusal',async()=>{
 const h=harness({submit:({update})=>{
  update(refunded);
  return Response.json({cause:[{code:2063}]},{status:400});
 }});
 await h.tick();
 assert.equal(h.dispatches(),1);
 assert.equal(h.outcomes[0].p_state,'refunded');
});

test('a partial manual refund arriving during dispatch routes to review after a refusal',async()=>{
 const h=harness({submit:({update,setPrior})=>{
  update({...approved,transaction_amount_refunded:2,status_detail:'partially_refunded'});
  setPrior([{...refund,amount:2}]);
  return Response.json({cause:[{code:2063}]},{status:400});
 }});
 await h.tick();
 assert.equal(h.outcomes[0].p_state,'review_required');
 assert.equal(h.outcomes[0].p_reason,'prior_partial_refund');
 assert.equal(await h.tick(),'idle');
 assert.equal(h.dispatches(),1);
});

test('wrong identity, value or revoked permit blocks dispatch',async()=>{
 for(const payment of [
  {...approved,id:777},{...approved,collector_id:777},{...approved,transaction_amount:9},
  {...approved,external_reference:'different-order'},{...approved,payment_method_id:'credit_card'}
 ]){
  const h=harness({payment});
  await h.tick();
  assert.equal(h.dispatches(),0);
  assert.equal(h.outcomes[0].p_reason,'payment_mismatch');
 }
 const h=harness({permit:false});
 await h.tick();
 assert.equal(h.dispatches(),0);
 assert.equal(h.outcomes[0].p_reason,'authorization_expired');
});

test('confirmed rejection or wrong POST amount after payment read-back goes to financial review',async()=>{
 for(const [submit,reason] of [
  [()=>Response.json({error:'insufficient_balance'},{status:400}),'insufficient_balance'],
  [()=>Response.json({...refund,amount:2}),'payment_mismatch'],
  [()=>new Response(null,{status:401}),'provider_rejected']
 ]){
  const h=harness({submit});
  await h.tick();
  assert.equal(h.outcomes[0].p_reason,reason);
  assert.equal(h.outcomes[0].p_state,'review_required');
 }
});

test('scheduler is default-off and refuses body, query and invalid keys',async()=>{
 const schedulerKey='k'.repeat(43);
 let calls=0;
 const runOne=()=>{calls++;return 'idle'};
 const opts={method:'POST',headers:{'x-pitacco-mp-refund-key':schedulerKey}};
 const url='https://fixture.invalid/tick';
 assert.equal((await createRefundTick({schedulerKey,runOne})(new Request(url,opts))).status,503);
 const handler=createRefundTick({enabled:true,schedulerKey,runOne});
 assert.equal((await handler(new Request(url,{method:'POST'}))).status,403);
 assert.equal((await handler(new Request(url+'?order_id=123',opts))).status,400);
 assert.equal((await handler(new Request(url,{...opts,body:'{}'}))).status,400);
 assert.equal(calls,0);
 assert.deepEqual(await (await handler(new Request(url,opts))).json(),{state:'idle'});
 assert.equal(calls,1);
});

test('scheduler accepts only zero-byte proxy bodies, never financial parameters',async()=>{
 const schedulerKey='k'.repeat(43);
 let calls=0;
 const handler=createRefundTick({enabled:true,schedulerKey,runOne:()=>{calls++;return 'idle'}});
 const url='https://fixture.invalid/tick';
 const opts={method:'POST',headers:{'x-pitacco-mp-refund-key':schedulerKey},duplex:'half'};
 const empty=new ReadableStream({start(c){c.close()}});
 assert.equal((await handler(new Request(url,{...opts,body:empty}))).status,200);
 assert.equal((await handler(new Request(url,{...opts,body:''}))).status,200);
 const nonempty=new ReadableStream({start(c){c.enqueue(new Uint8Array([32]));c.close()}});
 assert.equal((await handler(new Request(url,{...opts,body:nonempty}))).status,400);
 assert.equal((await handler(new Request(url,{...opts,headers:{...opts.headers,'content-length':'1'},body:''}))).status,400);
 assert.equal((await handler(new Request(url+'?order_id=123',{...opts,body:''}))).status,400);
 assert.equal(calls,2);
});
