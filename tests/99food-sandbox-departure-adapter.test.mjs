import test from 'node:test';
import assert from 'node:assert/strict';
import {createCipheriv,hkdfSync,createHash} from 'node:crypto';
import {createSandboxDepartureAdapter} from '../supabase/functions/_shared/99food-sandbox-departure-adapter.mjs';
import {executeSandboxDispatch} from '../supabase/functions/_shared/99food-sandbox-logistics.mjs';
import {sandboxRequestId} from '../supabase/functions/_shared/99food-sandbox-admission-plan.mjs';
const id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0');
const scope={environment:'sandbox',storeId:id(1),appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',orderId:'5764708296451753449',revision:3};
const intent={id:id(2),store_id:id(1),order_id:id(3),delivery_id:id(4),actor_id:id(5),external_order_id:scope.orderId};
const now=Math.floor(Date.now()/1000),expiration=now+600,master=Buffer.alloc(32,3),key=Buffer.from(hkdfSync('sha256',master,'pitacco-99food-v1','sandbox-credential-v1',32)),iv=Buffer.alloc(12,2);
const cipher=createCipheriv('aes-256-gcm',key,iv);
cipher.setAAD(Buffer.from(JSON.stringify(['99food','sandbox',scope.storeId,scope.appId,scope.appShopId,scope.revision,'auth-token',String(expiration)])));
const encrypted=Buffer.concat([iv,cipher.update('synthetic-token'),cipher.final(),cipher.getAuthTag()]).toString('base64url');
function fixture({blocked=false,missingPhone=false}={}){
 const state={order:{id:intent.order_id,store_id:id(1),source:'99food',status:'accepted',preparation_status:'ready',request_id:sandboxRequestId(scope),receipt:{is_test:true,test:true,provider_sandbox:true,environment:'sandbox',logistics:'loja',external_order_id:scope.orderId,provider_status:200}},delivery:{id:id(4),order_id:id(3),store_id:id(1),courier_id:id(6),source:'99food',logistics_provider:'loja',status:'retirada',collected_at:new Date((now-30)*1000).toISOString()},courier:{id:id(6),store_id:id(1),active:true,fleet_type:'propria',name:'Teste Entregador',phone:missingPhone?'':'+55 (21) 90000-0000'},departureAuthorized:true,limit_time:{pickup_time:now-30,delivery_time:now+900}};
 const calls=[],http=[];let status=200;
 const query=async(s,p)=>{calls.push({s,p});if(s.includes('food99_load_departure'))return{rows:[{state}]};if(s.includes('token_cache'))return{rows:[{store_id:scope.storeId,app_id:scope.appId,shop_id:scope.shopId,app_shop_id:scope.appShopId,revision:3,token_cipher:encrypted,expiration_raw:expiration}]};if(s.includes('food99_reserve_departure_bound'))return{rows:[{result:blocked?{token_unavailable:true}:{id:id(7)}}]};if(s.includes('food99_record_action')||s.includes('food99_commit_departure'))return{rows:[{ok:true}]};throw Error('unexpected_query');};
 const fetchImpl=async(u,o)=>{http.push({u,o});if(o.method==='POST'){status=400;return new Response('{"errno":0}')}return new Response(JSON.stringify({errno:0,data:{is_test:true,order_id:scope.orderId,shop:{shop_id:scope.shopId,app_shop_id:scope.appShopId},status,delivery_type:2,fulfillment_mode:0,pay_method:2,pay_channel:153,order_items:[]}}))};
 return {calls,http,state,query,adapter:createSandboxDepartureAdapter({query,pilotScope:scope,enabled:true,getMasterKey:async()=>master.toString('base64'),legacyJournalExists:async()=>false,intent,fetchImpl})};
}
const run=x=>executeSandboxDispatch({scope,actorId:intent.actor_id,deliveryId:intent.delivery_id},x.adapter);
test('scoped encrypted credential is bound before one exact dispatch POST',async()=>{
 const x=fixture();assert.deepEqual(await run(x),{status:'confirmed',providerStatus:400});
 const reserve=x.calls.find(v=>v.s.includes('food99_reserve_departure_bound'));
 assert.equal(reserve.p[10],createHash('md5').update(encrypted).digest('hex'));
 assert.equal(reserve.p[11],expiration);
 const posts=x.http.filter(v=>v.o.method==='POST');assert.equal(posts.length,1);
 assert.match(posts[0].o.body,/"order_id":5764708296451753449,/);
 assert.equal(JSON.parse(posts[0].o.body).courier_info.courier_phone,'21900000000');
 assert.ok(!JSON.stringify(x.calls).includes('synthetic-token'));
});
test('rotation guard rejection makes no POST',async()=>{const x=fixture({blocked:true});await assert.rejects(run(x),{message:'99FOOD_TOKEN_UNAVAILABLE',code:'55000'});assert.equal(x.http.filter(v=>v.o.method==='POST').length,0)});
test('missing required courier data blocks before provider call',async()=>{const x=fixture({missingPhone:true});await assert.rejects(run(x),/courier_identity_incomplete/);assert.equal(x.http.length,0)});

import {processTrackingSample} from '../supabase/functions/_shared/99food-sandbox-tracking-worker.mjs';
function trackingFixture({status=400,claim=true,arrival=false,after=status}={}){
 const x=fixture();
 x.state.order.receipt.provider_status=400;
 x.state.dispatchConfirmed=true;x.state.gpsCourierId=x.state.courier.id;
 x.state.coordinate={latitude:-22.7,longitude:-43.45,timestamp:now};x.state.arrivalProbe=arrival;
 const query=async(s,p)=>{
  if(s.includes('food99_tracking_candidate'))return {rows:[{candidate:x.state}]};
  if(s.includes('food99_claim_tracking_sample'))return {rows:[{ok:claim}]};
  return x.query(s,p);
 };
 const calls=[];let sent=false;
 const fetchImpl=async(u,o)=>{calls.push({u,o});if(o.method==='POST'){sent=true;return new Response('{"errno":0}');}return new Response(JSON.stringify({errno:0,data:{is_test:true,order_id:scope.orderId,shop:{shop_id:scope.shopId,app_shop_id:scope.appShopId},status:sent?after:status,delivery_type:2,fulfillment_mode:0,pay_method:2,pay_channel:153,order_items:[]}}))};
 return {calls,deps:{enabled:true,pilotScope:scope,query,getMasterKey:async()=>master.toString('base64'),fetchImpl}};
}
test('tracking sends latest confirmed own-delivery coordinates once',async()=>{
 const x=trackingFixture();assert.equal((await processTrackingSample(x.deps)).status,'tracking_sent');
 const posts=x.calls.filter(v=>v.o.method==='POST');assert.equal(posts.length,1);assert.match(posts[0].u.pathname,/updateCourierTrack$/);assert.equal(JSON.parse(posts[0].o.body).coordinate.latitude,-22.7);
});
test('tracking stops on terminal provider state or lost sample claim',async()=>{
 for(const x of [trackingFixture({status:600}),trackingFixture({claim:false})]){
  assert.equal((await processTrackingSample(x.deps)).status,'tracking_deferred');assert.equal(x.calls.filter(v=>v.o.method==='POST').length,0);
 }
});

test('arrival GPS probe distinguishes observed 400, transition to 500 and already 500, never sends completion',async()=>{
 for(const [status,after,expected] of [[400,500,'tracking_arrival_400_to_500'],[400,400,'tracking_arrival_400_observed'],[500,500,'tracking_arrival_500_observed']]){
  const x=trackingFixture({status,after,arrival:true});
  assert.equal((await processTrackingSample(x.deps)).status,expected);
  assert.equal(x.calls.filter(v=>v.o.method==='GET').length,2);
  const posts=x.calls.filter(v=>v.o.method==='POST');
  assert.equal(posts.length,1);assert.match(posts[0].u.pathname,/updateCourierTrack$/);
 }
});

import {processArrivalProbe} from '../supabase/functions/_shared/99food-sandbox-arrival-probe.mjs';
test('arrival info probe records provider observation without GPS or completing order',async()=>{
 for(const after of [400,500]){
 const x=fixture();x.state.order.receipt.provider_status=400;
 x.state.delivery.arrived_at=new Date(now*1000).toISOString();x.state.dispatchConfirmed=true;x.state.probeAuthorized=true;x.state.probePhase='customer_arrival';
 const calls=[],http=[];let sent=false;
 const query=async(s,p)=>{calls.push({s,p});
 if(s.includes('food99_arrival_probe_candidate'))return{rows:[{candidate:x.state}]};
 if(s.includes('food99_claim_arrival_probe'))return{rows:[{id:id(7)}]};
 if(s.includes('food99_record_arrival_probe'))return{rows:[{ok:true}]};
 return x.query(s,p);};
 const fetchImpl=async(u,o)=>{http.push({u,o});if(o.method==='POST'){sent=true;return new Response('{"errno":0}');}
 return new Response(JSON.stringify({errno:0,data:{is_test:true,order_id:scope.orderId,shop:{shop_id:scope.shopId,app_shop_id:scope.appShopId},status:sent?after:400,delivery_type:2,fulfillment_mode:0,pay_method:2,pay_channel:153,order_items:[]}}));};
 assert.deepEqual(await processArrivalProbe({enabled:true,pilotScope:scope,query,getMasterKey:async()=>master.toString('base64'),fetchImpl}),{status:'probe_observed',phase:'customer_arrival',method:'info',before:400,after});
 const posts=http.filter(v=>v.o.method==='POST');assert.equal(posts.length,1);assert.match(posts[0].u.pathname,/updateCourierInfo$/);
 assert.equal(JSON.parse(posts[0].o.body).coordinate,undefined);
 assert.deepEqual(calls.find(v=>v.s.includes('food99_record_arrival_probe')).p,[id(7),'observed',0,after]);
 assert.ok(!JSON.stringify(calls).includes('synthetic-token'));
 }
});
