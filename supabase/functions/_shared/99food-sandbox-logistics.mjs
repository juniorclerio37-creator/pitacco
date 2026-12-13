// Staged Food protocol logistics; no caller or production activation here.
// Contract: Food > Logistics API > Order Dispatched / Update Courier Track.
// Trusted server must supply current local state, authenticated provider detail,
// persisted exact-order reservation and credential. Never accept these from a browser.
import {exactId,normalize99FoodOrder} from './99food-order-core.mjs';
import {sandboxRequestId} from './99food-sandbox-admission-plan.mjs';
const fail=code=>{throw Error(code)};
const uuid=x=>typeof x==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(x);
const paths=Object.freeze({dispatch:'/v1/order/selfdelivery/dispatch',track:'/v1/order/selfdelivery/updateCourierTrack',info:'/v1/order/selfdelivery/updateCourierInfo'});
const object=x=>x!==null&&typeof x==='object'&&!Array.isArray(x);
const sec=x=>Number.isSafeInteger(x)&&x>=1000000000&&x<=9999999999;
const name=x=>typeof x==='string'&&x.trim().length>0&&x.length<=160&&!/[\u0000-\u001f\u007f]/.test(x);
function checkScope(s){
 if(s?.environment!=='sandbox'||!uuid(s.storeId)||!Number.isSafeInteger(s.revision)||s.revision<1||typeof s.appShopId!=='string'||!s.appShopId)fail('sandbox_scope_required');
 for(const k of ['orderId','shopId','appId'])if(typeof s[k]!=='string'||exactId(s[k])!==s[k])fail('invalid_scope_id');
 if(s.orderId===s.shopId||s.orderId===s.appId)fail('invalid_order_id');
}
function keysOnly(o,keys){return object(o)&&Object.keys(o).every(k=>keys.includes(k));}
function timeLimits(t,now){
 if(!keysOnly(t,['pickup_time','delivery_time'])||!sec(t.pickup_time)||!sec(t.delivery_time)||t.delivery_time<t.pickup_time||t.delivery_time>now+86400)fail('invalid_limit_time');
 return {pickup_time:t.pickup_time,delivery_time:t.delivery_time};
}
function courierInfo(c){
 const keys=['courier_name','courier_first_name','courier_last_name','courier_phone_code','courier_phone'];
 if(!keysOnly(c,keys)||!keys.slice(0,3).every(k=>name(c[k]))||typeof c.courier_phone_code!=='string'||!/^\+[1-9]\d{0,2}$/.test(c.courier_phone_code)||typeof c.courier_phone!=='string'||!/^\d{6,15}$/.test(c.courier_phone))fail('invalid_courier_info');
 return Object.fromEntries(keys.map(k=>[k,c[k]]));
}
function coordinate(c,now){
 if(!keysOnly(c,['latitude','longitude','timestamp'])||!Number.isFinite(c.latitude)||Math.abs(c.latitude)>90||!Number.isFinite(c.longitude)||Math.abs(c.longitude)>180||(c.latitude===0&&c.longitude===0)||!sec(c.timestamp)||c.timestamp>now+5||c.timestamp<now-60)fail('invalid_or_stale_gps');
 return {latitude:c.latitude,longitude:c.longitude,timestamp:c.timestamp};
}
function official(raw,s){
 if(raw?.data?.is_test!==true&&raw?.data?.is_test!==1)fail('provider_test_marker_required');
 const o=normalize99FoodOrder(raw,s);
 if(o.mode!=='own'||o.terminal)fail('provider_state_blocked');
 return o;
}
function local(scope,state,action){
 const {order:o,delivery:d,courier:c}=state??{};
 if(!o||!d||!c||!uuid(o.id)||!uuid(d.id)||!uuid(c.id)||o.store_id!==scope.storeId||d.store_id!==scope.storeId||(c.store_id!==scope.storeId&&state.courierStoreAuthorized!==true)||d.order_id!==o.id||d.courier_id!==c.id||c.active!==true||c.fleet_type!=='propria'||o.source!=='99food'||d.source!=='99food'||d.logistics_provider!=='loja'||o.status!=='accepted'||o.preparation_status!=='ready'||o.request_id!==sandboxRequestId(scope)||o.receipt?.provider_sandbox!==true||o.receipt?.is_test!==true||o.receipt?.test!==true||o.receipt?.environment!=='sandbox'||o.receipt?.logistics!=='loja'||o.receipt?.external_order_id!==scope.orderId)fail('local_departure_not_authorized');
 if(action==='info'||action==='pretrack'){
  const phase=state.probePhase;
  if(state.probeAuthorized!==true||!['allocation','store_arrival','customer_arrival'].includes(phase))fail('probe_not_authorized');
  if(phase==='allocation'&&!(d.status==='atribuida'&&d.collected_at==null)||phase==='store_arrival'&&!(d.status==='aceita'&&Number.isFinite(Date.parse(d.collected_at)))||phase==='customer_arrival'&&!(d.status==='retirada'&&state.dispatchConfirmed===true&&Number.isFinite(Date.parse(d.arrived_at))))fail('probe_phase_blocked');
  if(action==='pretrack'&&phase==='customer_arrival')fail('probe_phase_blocked');
 }else if(d.status!=='retirada'||!Number.isFinite(Date.parse(d.collected_at))||state.departureAuthorized!==true)fail('local_departure_not_authorized');
 return {o,d,c};
}
export function planSandboxLogistics({scope,state,provider,action,now=Math.floor(Date.now()/1000)}){
 checkScope(scope);
 const {o,d,c}=local(scope,state,action);
 const p=official(provider,scope);
 if(!sec(now))fail('invalid_clock');
 let parameters;
 if(action==='dispatch'){
  if(p.status!==200||o.receipt.provider_status!==200)fail('dispatch_state_blocked');
  parameters={courier_info:courierInfo(c.provider_info),limit_time:timeLimits(state.limit_time,now)};
 }else if(action==='info'||action==='pretrack'){
  const allowed=state.probePhase==='customer_arrival'?[400,500]:[200];
  if(!allowed.includes(p.status)||!allowed.includes(o.receipt.provider_status))fail('probe_provider_state_blocked');
  if(action==='info')parameters={courier_info:courierInfo(c.provider_info),limit_time:timeLimits(state.limit_time,now)};
  else{
   if(state.infoConfirmed!==true||state.gpsCourierId!==c.id)fail('probe_tracking_not_authorized');
   parameters={limit_time:timeLimits(state.limit_time,now),coordinate:coordinate(state.coordinate,now)};
  }
 }else if(action==='track'){
  if(![400,500].includes(p.status)||![400,500].includes(o.receipt.provider_status)||state.dispatchConfirmed!==true||state.gpsCourierId!==c.id)fail('tracking_state_blocked');
  parameters={limit_time:timeLimits(state.limit_time,now),coordinate:coordinate(state.coordinate,now)};
 }else fail('unknown_logistics_action');
 return {path:paths[action==='pretrack'?'track':action],method:'POST',orderId:scope.orderId,parameters,deliveryId:d.id};
}
// Explicit opt-in, independent from existing ready, cancel and PIN transport.
export function createSandboxLogisticsTransport({enabled=false,getToken,fetchImpl=fetch}={}){
 return {async send(scope,plan){
  if(enabled!==true||typeof getToken!=='function'||typeof fetchImpl!=='function')fail('logistics_disabled');
  checkScope(scope);
  if(plan?.method!=='POST'||plan.orderId!==scope.orderId||!uuid(plan.deliveryId)||!Object.values(paths).includes(plan.path))fail('invalid_logistics_plan');
  const now=Math.floor(Date.now()/1000),p=plan.parameters;
  let params;
  if(plan.path===paths.dispatch||plan.path===paths.info){
   if(!keysOnly(p,['courier_info','limit_time']))fail('invalid_logistics_plan');
   params={courier_info:courierInfo(p.courier_info),limit_time:timeLimits(p.limit_time,now)};
  }else{
   if(!keysOnly(p,['limit_time','coordinate']))fail('invalid_logistics_plan');
   params={limit_time:timeLimits(p.limit_time,now),coordinate:coordinate(p.coordinate,now)};
  }
  const t=await getToken(scope);
  if(!t||['environment','storeId','appId','shopId','appShopId','revision'].some(k=>t[k]!==scope[k])||typeof t.token!=='string'||!t.token||t.token.length>4096||!Number.isSafeInteger(t.expiration)||t.expiration<=now+30)fail('token_scope_or_expiration');
  // Keep the int64 order ID as exact numeric JSON, never Number().
  const body='{"auth_token":'+JSON.stringify(t.token)+',"order_id":'+scope.orderId+','+JSON.stringify(params).slice(1);
  try{
   const response=await fetchImpl(new URL(plan.path,'https://openapi.99food.com'),{method:'POST',headers:{'content-type':'application/json'},body,redirect:'error',cache:'no-store',signal:AbortSignal.timeout(9000)});
   if(!response.body)fail('empty_response');
   const reader=response.body.getReader();let n=0;const chunks=[];
   try{while(true){const v=await reader.read();if(v.done)break;n+=v.value.length;if(n>65536){await reader.cancel();fail('response_limit')}chunks.push(v.value)}}finally{reader.releaseLock()}
   const bytes=new Uint8Array(n);let pos=0;for(const c of chunks){bytes.set(c,pos);pos+=c.length;}
   const v=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes));
   return {httpOk:response.ok,errno:Number.isSafeInteger(v?.errno)?v.errno:null};
  }catch{fail('logistics_outcome_unconfirmed')}
 }};
}
// Only the future trusted adapter can make this operational. Reserve must be
// atomic and durable, revalidate the departure and bind the exact delivery.
// Ambiguous POST never becomes a retry; the adapter must reconcile with GET.
export async function executeSandboxDispatch({scope,actorId,deliveryId},adapter){
 if(!uuid(actorId)||!uuid(deliveryId))fail('invalid_dispatch_request');
 checkScope(scope);
 const state=await adapter.authorizeAndLoad({scope,actorId,deliveryId});
 if(state?.delivery?.id!==deliveryId)fail('delivery_mismatch');
 const plan=planSandboxLogistics({scope,state,provider:await adapter.detail(scope),action:'dispatch'});
 const reservation=await adapter.reserve({scope,actorId,deliveryId,expectedProviderStatus:200});
 if(reservation?.acquired!==true||!uuid(reservation.id))return {status:'reconciliation_required'};
 const ref={scope,actorId,deliveryId,reservationId:reservation.id};
 let ack;
 try{ack=await adapter.send(scope,plan)}catch{
  await adapter.record({...ref,state:'unconfirmed'});
  return {status:'reconciliation_required'};
 }
 if(ack?.httpOk!==true||ack.errno!==0){
  await adapter.record({...ref,state:'unconfirmed'});
  return {status:'reconciliation_required'};
 }
 await adapter.record({...ref,state:'api_acknowledged'});
 let observed;
 try{observed=official(await adapter.detail(scope),scope)}catch{return {status:'reconciliation_required'}}
 if(![400,500].includes(observed.status))return {status:'reconciliation_required'};
 if(await adapter.commit({...ref,providerStatus:observed.status})!==true)return {status:'reconciliation_required'};
 return {status:'confirmed',providerStatus:observed.status};
}
