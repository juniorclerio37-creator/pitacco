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
