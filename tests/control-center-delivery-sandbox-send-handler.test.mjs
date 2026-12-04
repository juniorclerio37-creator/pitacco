import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createSandboxSendHandler} from '../supabase/functions/integration-delivery-sandbox-send/handler.mjs';
const id=n=>'be100000-0000-0000-0000-'+String(n).padStart(12,'0');
const input={store_id:id(1),provider:'lalamove',scenario_id:id(2),fee_cents:900,confirmed:true};
const auth={authorized:true,store_id:id(1),provider:'lalamove',scenario_id:id(2),fee_cents:900,environment:'sandbox',reservation_id:id(3)};
function fixture({denied=false,missing=false,changed=false,enabled=true}={}){
 let calls=[],reads=0;
 const handle=createSandboxSendHandler({enabled,authorize:async()=>{calls.push('authorize');return denied?null:changed&&++reads>1?{...auth,reservation_id:id(9)}:auth},loadFixture:async()=>{calls.push('fixture');return missing?null:{sender:{},recipient:{}}},run:async({reservationId,recheck})=>{assert.equal(reservationId,id(3));await recheck();calls.push('send');return {state:'uncertain'}}});
 return {handle,calls};
}
const request=(body=input,origin='https://admin.pitacco.com.br')=>new Request('https://example.invalid/send',{method:'POST',headers:{authorization:'Bearer fixture',origin},body:JSON.stringify(body)});
test('exact authorized scenario invokes existing runner once after recheck, returns uncertainty',async()=>{
 const f=fixture();const r=await f.handle(request());assert.equal(r.status,200);assert.deepEqual(await r.json(),{state:'uncertain',scenario_id:id(2),environment:'sandbox'});assert.deepEqual(f.calls,['authorize','fixture','authorize','send']);
});
test('forged body, foreign origin, missing fixture, changed authorization and disabled server never send',async()=>{
 for(const [options,body,origin] of [[{}, {...input,recipient:{}},undefined],[{},input,'https://app.pitacco.com.br'],[{denied:true},input,undefined],[{missing:true},input,undefined],[{changed:true},input,undefined],[{enabled:false},input,undefined]]){
  const f=fixture(options);const r=await f.handle(request(body,origin));assert.ok(r.status>=400);assert.ok(!f.calls.includes('send'));
 }
});

test('cancel uses separate enable flag and exact intent; no new booking allowed',async()=>{
 let calls=0;
 const cancelInput={action:'cancel',store_id:id(1),provider:'lalamove',scenario_id:id(2),fee_ack:true,store_has_package:true};
 const h=createSandboxSendHandler({enabled:false,cancelEnabled:true,authorizeCancel:async()=>({...auth,intent_id:id(4)}),runCancel:async({intentId,recheck})=>{assert.equal(intentId,id(4));await recheck();calls++;return {state:'cancellation_requested'}}});
 assert.equal((await h(request({...cancelInput,store_has_package:false}))).status,400);
 const r=await h(request(cancelInput));assert.equal(r.status,200);assert.equal((await r.json()).allowNewDispatch,false);assert.equal(calls,1);
});

test('99 cancellation and reconciliation independent of send flag; exact scope and confirmations',async()=>{
 const input={action:'cancel99',scenario_id:id(2),fee_ack:true,store_has_package:true};
 let calls=0;
 const handle=createSandboxSendHandler({enabled:false,cancel99Enabled:true,reconcile99Enabled:true,authorizeCancel99:async args=>({authorized:true,scenario_id:id(2),intent_id:id(3),accountId:id(4),credentialRevision:1,environment:'sandbox',reconcile:args.p_reconcile}),runCancel99:async({reconcile,recheck})=>{await recheck();calls++;return {state:reconcile?'cancellation_observed':'uncertain',allowNewDispatch:false}}});
 assert.equal((await handle(request({...input,store_has_package:false}))).status,400);
 assert.equal((await handle(request(input))).status,200);
 const r=await handle(request({action:'reconcile99',scenario_id:id(2)}));assert.equal(r.status,200);assert.equal((await r.json()).allowNewDispatch,false);assert.equal(calls,2);
});

test('partner comparison uses exact authorized store and strips booking path',async()=>{
 const input={action:'partnerQuote',provider:'uber-direct',store_id:id(1),confirmed:true};let calls=0;
 const handle=createSandboxSendHandler({partnerQuoteEnabled:true,authorizePartnerQuote:async()=>({authorized:true,provider:'uber-direct',storeId:id(1),receiverId:id(2),credentialRevision:1,accountReference:id(3),environment:'sandbox',serviceMappings:[]}),runPartnerQuote:async({recheck})=>{await recheck();calls++;return [{fee_cents:900,contractible:false}]}});
 assert.equal((await handle(request({...input,address:'real customer'}))).status,400);
 const r=await handle(request(input));assert.equal(r.status,200);assert.equal((await r.json()).persisted,false);assert.equal(calls,1);
});

test('Lalamove enrollment requires same owner session and does not dispatch',async()=>{
 const input={action:'lalamoveEnroll',store_id:id(1),vehicle:'bike',confirmed:true};
 const scope={authorized:true,environment:'sandbox',provider:'lalamove',storeId:id(1),receiverId:id(2),actorId:id(3),sessionId:id(4),credentialRevision:1,accountReference:'test-account',serviceMappings:[]};
 let calls=0;
 const make=changed=>{let reads=0;return createSandboxSendHandler({lalamoveEnrollEnabled:true,authorizePartnerQuote:async()=>changed&&++reads>1?{...scope,sessionId:id(9)}:scope,runPartnerQuote:async({enrollVehicle,recheck})=>{await recheck();calls++;return {scenario_id:id(5),vehicle:enrollVehicle,fee_cents:900,expires_at:'2099-01-01T00:00:00Z',dispatch_sent:false}}})};
 assert.equal((await make(false)(request({...input,order_id:id(9)}))).status,400);
 assert.equal((await make(true)(request(input))).status,503);
 assert.equal(calls,0);
 const r=await make(false)(request(input));assert.equal(r.status,200);assert.equal((await r.json()).dispatch_sent,false);assert.equal(calls,1);
});

test('99 store quote cannot cross account or fall back to global',async()=>{
 const input={action:'quoteStore99',store_id:id(1),confirmed:true};
 const scope={authorized:true,environment:'sandbox',storeId:id(1),accountId:id(2),actorId:id(3),sessionId:id(4),credentialRevision:1};
 let calls=0;
 const make=changed=>{let reads=0;return createSandboxSendHandler({storeQuote99Enabled:true,authorizeStoreQuote99:async()=>changed&&++reads>1?{...scope,storeId:id(9)}:scope,runStoreQuote99:async({storeId,recheck})=>{await recheck();calls++;return {quoteId:id(5),storeId,environment:'sandbox',credentialRevision:1,feeCents:900}}})};
 assert.equal((await make(false)(request({...input,account_id:id(9)}))).status,400);
 assert.equal((await make(true)(request(input))).status,503);
 const r=await make(false)(request(input));assert.equal(r.status,200);assert.equal((await r.json()).reservation_available,false);assert.equal(calls,1);
});

test('99 store send requires the exact authorized store, fee and single reservation',async()=>{
 const body={action:'sendStore99',store_id:id(1),scenario_id:id(2),fee_cents:900,confirmed:true};
 const a={authorized:true,environment:'sandbox',storeId:id(1),scenario_id:id(2),reservation_id:id(3),accountId:id(4),credentialRevision:1,fee_cents:900};
 let calls=0;
 const make=changed=>{let reads=0;return createSandboxSendHandler({storeSend99Enabled:true,authorizeStoreSend99:async()=>changed&&++reads>1?{...a,storeId:id(9)}:a,runStoreSend99:async({storeId,recheck})=>{await recheck();assert.equal(storeId,id(1));calls++;return {state:'uncertain'}}})};
 assert.equal((await make(false)(request({...body,confirmed:false}))).status,400);
 assert.equal((await make(true)(request(body))).status,503);
 assert.equal(calls,0);
 const r=await make(false)(request(body));assert.equal(r.status,200);assert.equal((await r.json()).state,'uncertain');assert.equal(calls,1);
});

test('99 store cancellation and confirmation are store-bound, with no new dispatch',async()=>{
 const body={action:'cancelStore99',store_id:id(1),scenario_id:id(2),fee_ack:true,store_has_package:true};
 const a={authorized:true,environment:'sandbox',storeId:id(1),scenario_id:id(2),intent_id:id(3),accountId:id(4),credentialRevision:1};
 let calls=0;
 const handle=createSandboxSendHandler({storeCancel99Enabled:true,storeReconcile99Enabled:true,authorizeStoreCancel99:async args=>({...a,reconcile:args.p_reconcile}),runStoreCancel99:async({storeId,reconcile,recheck})=>{await recheck();assert.equal(storeId,id(1));calls++;return {state:reconcile?'cancellation_observed':'uncertain',allowNewDispatch:false}}});
 assert.equal((await handle(request({...body,store_has_package:false}))).status,400);
 assert.equal((await handle(request({...body,store_id:id(9)}))).status,403);
 assert.equal((await handle(request(body))).status,200);
 const r=await handle(request({action:'reconcileStore99',store_id:id(1),scenario_id:id(2)}));assert.equal(r.status,200);assert.equal((await r.json()).allowNewDispatch,false);assert.equal(calls,2);
});

test('scenario preparation redacts trusted fixture data and never dispatches',async()=>{
 let calls=0;const body={action:'prepareScenario',provider:'99entrega',store_id:id(1)};
 const handler=createSandboxSendHandler({prepareScenario:async()=>{calls++;return {state:'prepared',reason:'quote_ready',vehicles:['moto'],expires_at:'2099-01-01T00:00:00Z',provider_called:false,dispatch_sent:false,secret:'never-return'}}});
 assert.equal((await handler(request({...body,address:'real customer'}))).status,400);
 const r=await handler(request(body));assert.equal(r.status,200);const d=await r.json();assert.equal(d.dispatch_sent,false);assert.equal(d.secret,undefined);assert.equal(calls,1);
});
