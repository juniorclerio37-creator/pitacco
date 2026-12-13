import test from 'node:test';
import assert from 'node:assert/strict';
import {planSandboxLogistics as plan,createSandboxLogisticsTransport as transport,executeSandboxDispatch as dispatch} from '../supabase/functions/_shared/99food-sandbox-logistics.mjs';
import {sandboxRequestId} from '../supabase/functions/_shared/99food-sandbox-admission-plan.mjs';
const id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0');
const scope={environment:'sandbox',storeId:id(1),appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',orderId:'5764708296451753449',revision:3};
const now=Math.floor(Date.now()/1000);
const provider=(status=200,delivery_type=2)=>({errno:0,data:{is_test:true,order_id:scope.orderId,shop:{shop_id:scope.shopId,app_shop_id:scope.appShopId},status,delivery_type,fulfillment_mode:0,pay_method:2,pay_channel:153,order_items:[]}});
function state(status=200){return {order:{id:id(2),store_id:id(1),source:'99food',status:'accepted',preparation_status:'ready',request_id:sandboxRequestId(scope),receipt:{is_test:true,test:true,provider_sandbox:true,environment:'sandbox',logistics:'loja',external_order_id:scope.orderId,provider_status:status}},delivery:{id:id(3),order_id:id(2),store_id:id(1),courier_id:id(4),source:'99food',logistics_provider:'loja',status:'retirada',collected_at:new Date((now-120)*1000).toISOString()},courier:{id:id(4),store_id:id(1),active:true,fleet_type:'propria',provider_info:{courier_name:'Test Courier',courier_first_name:'Test',courier_last_name:'Courier',courier_phone_code:'+55',courier_phone:'21900000000'}},departureAuthorized:true,dispatchConfirmed:status===400,gpsCourierId:id(4),limit_time:{pickup_time:now-120,delivery_time:now+1200},coordinate:{latitude:-22.7,longitude:-43.45,timestamp:now}}}
const make=(s=state(),p=provider(),action='dispatch')=>plan({scope,state:s,provider:p,action,now});
test('dispatch only after actual authorized departure, never ready allocation or collection',()=>{
 const x=make();assert.match(x.path,/selfdelivery\/dispatch$/);assert.equal(x.orderId,scope.orderId);
 for(const status of ['pendente','atribuida','aceita','cancelada','entregue']){const s=state();s.delivery.status=status;assert.throws(()=>make(s),/local_departure_not_authorized/)}
 const s=state();s.departureAuthorized=false;assert.throws(()=>make(s),/local_departure_not_authorized/);
});
test('dispatch blocked for mismatched courier, store, existing external dispatch or platform delivery',()=>{
 let s=state();s.courier.store_id=id(9);assert.throws(()=>make(s),/local_departure_not_authorized/);
 s=state();s.delivery.courier_id=id(9);assert.throws(()=>make(s),/local_departure_not_authorized/);
 assert.throws(()=>make(state(400),provider(400)),/dispatch_state_blocked/);
 assert.throws(()=>make(state(),provider(200,1)),/provider_state_blocked/);
});
test('GPS is exact active order and courier, fresh real coordinates, confirmed dispatch only',()=>{
 assert.match(make(state(400),provider(400),'track').path,/updateCourierTrack$/);
 for(const mutate of [s=>s.dispatchConfirmed=false,s=>s.gpsCourierId=id(9),s=>s.coordinate.timestamp=now-61,s=>s.coordinate.latitude=91,s=>{s.coordinate.latitude=0;s.coordinate.longitude=0}]){
 const s=state(400);mutate(s);assert.throws(()=>make(s,provider(400),'track'));}
 for(const status of [200,600,922])assert.throws(()=>make(state(status),provider(status),'track'));
});
test('no arrival or delivered endpoint and missing courier or ETA fails closed',()=>{
 assert.throws(()=>make(state(),provider(),'arrival'),/unknown_logistics_action/);
 assert.throws(()=>make(state(),provider(),'delivered'),/unknown_logistics_action/);
 const s=state();delete s.limit_time.delivery_time;assert.throws(()=>make(s),/invalid_limit_time/);
 const t=state();delete t.courier.provider_info.courier_phone;assert.throws(()=>make(t),/invalid_courier_info/);
});
const token={...scope,token:'synthetic-test-token',expiration:now+600};
test('transport is disabled by default and preserves numeric int64, nested parameters',async()=>{
 const calls=[];const deps={getToken:async()=>token,fetchImpl:async(u,o)=>{calls.push({u,o});return new Response('{"errno":0,"data":null}') }};
 await assert.rejects(transport(deps).send(scope,make()),/logistics_disabled/);
 const t=transport({...deps,enabled:true});
 assert.deepEqual(await t.send(scope,make()),{httpOk:true,errno:0});
 assert.match(calls[0].o.body,/"order_id":5764708296451753449,/);
 assert.equal(calls[0].u.origin,'https://openapi.99food.com');
 assert.equal(JSON.parse(calls[0].o.body).courier_info.courier_name,'Test Courier');
 await t.send(scope,make(state(400),provider(400),'track'));
 assert.equal(JSON.parse(calls[1].o.body).coordinate.latitude,-22.7);
});
test('transport denies production, unrelated credentials and invented endpoint',async()=>{
 let calls=0;const t=transport({enabled:true,getToken:async()=>({...token,shopId:'1'}),fetchImpl:async()=>{calls++;return new Response('{}')}});
 await assert.rejects(t.send(scope,make()),/token_scope_or_expiration/);
 await assert.rejects(t.send({...scope,environment:'production'},make()),/sandbox_scope_required/);
 await assert.rejects(t.send(scope,{...make(),path:'/v1/order/selfdelivery/arrival'}),/invalid_logistics_plan/);
 assert.equal(calls,0);
});
function adapter({acquired=true,sendError=false,after=400,commit=true}={}){
 const calls=[];let reads=0;
 return {calls,authorizeAndLoad:async()=>state(),detail:async()=>provider(++reads===1?200:after),reserve:async()=>{calls.push('reserve');return{acquired,id:id(5)}},send:async()=>{calls.push('send');if(sendError)throw Error('timeout');return{httpOk:true,errno:0}},record:async x=>calls.push(x.state),commit:async()=>{calls.push('commit');return commit}};
}
const run=a=>dispatch({scope,actorId:id(6),deliveryId:id(3)},a);
test('dispatch requires durable reservation, acknowledged response and fresh official confirmation',async()=>{
 const a=adapter();assert.deepEqual(await run(a),{status:'confirmed',providerStatus:400});assert.deepEqual(a.calls,['reserve','send','api_acknowledged','commit']);
 const b=adapter({acquired:false});assert.equal((await run(b)).status,'reconciliation_required');assert.deepEqual(b.calls,['reserve']);
 const c=adapter({after:200});assert.equal((await run(c)).status,'reconciliation_required');assert.deepEqual(c.calls,['reserve','send','api_acknowledged']);
});
test('ambiguous POST never repeats and no local commit',async()=>{
 const a=adapter({sendError:true});assert.equal((await run(a)).status,'reconciliation_required');assert.deepEqual(a.calls,['reserve','send','unconfirmed']);
});

test('isolated predeparture info uses documented fields only and never dispatches',async()=>{
 const s=state();s.probeAuthorized=true;s.probePhase='allocation';s.delivery.status='atribuida';s.delivery.collected_at=null;s.departureAuthorized=false;
 const p=make(s,provider(200),'info');
 assert.match(p.path,/updateCourierInfo$/);
 assert.deepEqual(Object.keys(p.parameters).sort(),['courier_info','limit_time']);
 assert.throws(()=>make(s,provider(200),'dispatch'),/local_departure_not_authorized/);
 const t=transport({enabled:true,getToken:async()=>token,fetchImpl:async(u,o)=>{
  assert.match(u.pathname,/updateCourierInfo$/);assert.equal(JSON.parse(o.body).coordinate,undefined);assert.equal(JSON.parse(o.body).delivery_status,undefined);return new Response('{"errno":0}');
 }});
 await t.send(scope,p);
 s.probeAuthorized=false;assert.throws(()=>make(s,provider(200),'info'),/probe_not_authorized/);
});
test('arrival probes require actual button stage; GPS is separate and only after info ACK',()=>{
 const s=state();s.probeAuthorized=true;s.probePhase='store_arrival';s.delivery.status='aceita';
 assert.match(make(s,provider(200),'info').path,/updateCourierInfo$/);
 assert.throws(()=>make(s,provider(200),'pretrack'),/probe_tracking_not_authorized/);
 s.infoConfirmed=true;assert.match(make(s,provider(200),'pretrack').path,/updateCourierTrack$/);
 assert.throws(()=>make(s,provider(400),'info'),/probe_provider_state_blocked/);
 const c=state(400);c.probeAuthorized=true;c.probePhase='customer_arrival';
 assert.throws(()=>make(c,provider(400),'info'),/probe_phase_blocked/);
 c.delivery.arrived_at=new Date(now*1000).toISOString();
 assert.match(make(c,provider(400),'info').path,/updateCourierInfo$/);
 assert.throws(()=>make(c,provider(400),'pretrack'),/probe_phase_blocked/);
});
