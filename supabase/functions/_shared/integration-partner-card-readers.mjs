// Read-only sandbox provider status adapters. Never treat webhook input alone as authority.
// Official API: https://developer.uber.com/docs/deliveries/daas/references/api/webhooks/delivery-status-webhook
// https://developers.lalamove.com/ (Order Details / Driver Details)
// https://entrega-api.99app.com/doc/api_reference.html (Order Detail)
const id=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{1,160}$/.test(v);
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const text=(v,max=100)=>typeof v==='string'&&v.trim()&&v.length<=max&&!/[\u0000-\u001f\u007f]/.test(v)?v.trim():null;
const eta=v=>typeof v==='string'&&Number.isFinite(Date.parse(v))?Date.parse(v):null;
const vehicles={bicycle:'bike',car:'car',van:'van',truck:'truck',scooter:'moto',motorcycle:'moto',walker:'walking',entrega_moto:'moto',entrega_car:'car'};
const mode=v=>Object.hasOwn(vehicles,v)?vehicles[v]:null;
function guard(c){
 if(c?.environment!=='sandbox'||c.environmentVerified!==true||c.testFixture!==true||c.bindingVerified!==true||!id(c.providerOrderId))throw Error('unverified_context');
}
async function get(url,headers,fetcher,optional=false){
 let r;try{r=await fetcher(url,{method:'GET',headers:{...headers,accept:'application/json'},redirect:'error',signal:AbortSignal.timeout(8000)})}catch{throw Error('provider_unavailable')}
 if(optional&&r.status===403)return null;
 if(!r.ok)throw Error(r.status===401||r.status===403?'authentication_rejected':'provider_unavailable');
 try{return await r.json()}catch{throw Error('invalid_response')}
}
function auth(c){if(!text(c.accessToken,8192)||/\s/.test(c.accessToken))throw Error('invalid_credentials');return {authorization:'Bearer '+c.accessToken}}
function card(provider,state,vehicle,driver=null){
 return {provider,state,vehicle,verified:true,...(driver?{assignmentId:driver.assignmentId,driver}:{}),channel:'order_card'};
}
function driver(assignmentId,name,plate,vehicle,pickupEta=null,deliveryEta=null){
 return {assignmentId,assignmentVerified:true,name:text(name),plate:text(plate,20),vehicle,pickupEta,deliveryEta};
}
export async function read99EntregaTestCard(c,{fetcher=fetch}={}){
 guard(c);if(!id(c.externalOrderId))throw Error('unverified_context');
 const url=new URL('https://entrega-api.99app.com/entrega/v1/order/detail');url.searchParams.set('external_order_id',c.externalOrderId);
 const body=await get(url.href,auth(c),fetcher),d=body?.data;
 if(body?.errno!==0||!d||d.external_order_id!==c.externalOrderId||!id(d.order_id)||!(d.new_order_id===''||id(d.new_order_id)))throw Error('invalid_response');
 const states={finding:'searching',waiting:'courier_on_way',delivering:'in_delivery',completed:'delivered',canceled:'attention',closed:'attention'};
 if(!Object.hasOwn(states,d.status))throw Error('invalid_response');
 const vehicle=mode(d.vehicle_type);
 if(d.order_id!==c.providerOrderId||d.new_order_id)return card('99entrega','reassigning',vehicle);
 const state=states[d.status],info=d.driver_info;
 // Waiting does not distinguish arrival; never infer it from coordinates.
 const active=['courier_on_way','in_delivery'].includes(state);
 return {...card('99entrega',state,vehicle,active&&info?driver(d.order_id,info.name,info.vehicle_info?.plate_no,vehicle):null),...(state==='attention'?{occurrence:'delivery_issue'}:{})};
}
export async function readUberDirectTestCard(c,{fetcher=fetch}={}){
 guard(c);if(!uuid.test(c.customerId||'')||!c.providerOrderId.startsWith('del_'))throw Error('unverified_context');
 const d=await get('https://api.uber.com/v1/customers/'+c.customerId+'/deliveries/'+c.providerOrderId,auth(c),fetcher);
 // A return is a distinct trip. Require a unique linked ret_ ID and the
 // reverse link before treating its completion as evidence of a return.
 const states={pending:'searching',pickup:'courier_on_way',pickup_complete:'in_delivery',dropoff:'in_delivery',delivered:'delivered',canceled:'attention',returned:'attention'};
 if(d?.id!==c.providerOrderId||d.live_mode!==false||!Object.hasOwn(states,d.status))throw Error('invalid_response');
 if(['canceled','returned'].includes(d.status)){
  const links=d.related_deliveries;
  if(links!=null&&!Array.isArray(links))return {...card('uber-direct','attention',null),cancellationObserved:false,occurrence:'return_checking'};
  const returns=(links||[]).filter(x=>x?.relationship==='returned');
  if(returns.length||d.status==='returned'){
   if(returns.length!==1||!/^ret_[A-Za-z0-9_-]{1,156}$/.test(returns[0]?.id||''))return {...card('uber-direct','attention',null),cancellationObserved:false,occurrence:'return_checking'};
   const returnId=returns[0].id;
   let ret;
   try{ret=await get('https://api.uber.com/v1/customers/'+c.customerId+'/deliveries/'+returnId,auth(c),fetcher)}catch{return {...card('uber-direct','attention',null),cancellationObserved:false,occurrence:'return_checking'};}
   if(ret?.id!==returnId||ret.live_mode!==false||!Array.isArray(ret.related_deliveries)||ret.related_deliveries.filter(x=>x?.relationship==='original').length!==1||!ret.related_deliveries.some(x=>x?.relationship==='original'&&x.id===d.id))return {...card('uber-direct','attention',null),cancellationObserved:false,occurrence:'return_checking'};
   const occurrence=ret.status==='delivered'&&d.status==='returned'?'return_reported':['pending','pickup','pickup_complete','dropoff'].includes(ret.status)&&d.status==='canceled'?'return_in_progress':'return_checking';
   return {...card('uber-direct','attention',null),cancellationObserved:false,occurrence};
  }
  // No return reference is not proof that a post-pickup issue was resolved.
  return {...card('uber-direct','attention',null),cancellationObserved:d.status==='canceled'&&!d.undeliverable_reason,occurrence:'delivery_issue'};
 }
 let state=states[d.status];if(state==='searching'&&c.previousAssignmentVerified===true)state='reassigning';
 // courier_imminent means one minute away, not actual arrival.
 const active=['courier_on_way','in_delivery'].includes(state);
 const vehicle=active?mode(d.courier?.vehicle_type):null;
 const assignment=id(d.batch_id)?d.batch_id:id(d.route_id)?d.route_id:null;
 return {...card('uber-direct',state,vehicle,active&&assignment&&d.courier?driver(assignment,d.courier.name,d.courier.vehicle_license_plate,vehicle,eta(d.pickup_eta),eta(d.dropoff_eta)):null),cancellationObserved:d.status==='canceled'};
}
async function lalaGet(c,path,fetcher,now,optional=false){
 if(!text(c.apiKey,256)||!c.apiKey.startsWith('pk_test')||!text(c.apiSecret,1024)||!c.apiSecret.startsWith('sk_test'))throw Error('invalid_credentials');
 const t=now(),enc=new TextEncoder(),key=await crypto.subtle.importKey('raw',enc.encode(c.apiSecret),{name:'HMAC',hash:'SHA-256'},false,['sign']);
 const digest=await crypto.subtle.sign('HMAC',key,enc.encode(t+'\r\nGET\r\n'+path+'\r\n\r\n'));
 const signature=[...new Uint8Array(digest)].map(b=>b.toString(16).padStart(2,'0')).join('');
 return get('https://rest.sandbox.lalamove.com'+path,{Authorization:'hmac '+c.apiKey+':'+t+':'+signature,Market:'BR','Request-ID':crypto.randomUUID()},fetcher,optional);
}
export async function readLalamoveTestCard(c,{fetcher=fetch,now=Date.now}={}){
 guard(c);if(!/^\d{1,19}$/.test(c.providerOrderId))throw Error('unverified_context');
 const path='/v3/orders/'+c.providerOrderId;
 const order=(await lalaGet(c,path,fetcher,now))?.data;
 const states={ASSIGNING_DRIVER:'searching',ON_GOING:'courier_on_way',PICKED_UP:'in_delivery',COMPLETED:'delivered',CANCELED:'attention',REJECTED:'attention',EXPIRED:'attention'};
 if(order?.orderId!==c.providerOrderId||!Object.hasOwn(states,order.status))throw Error('invalid_response');
 let state=states[order.status];if(state==='searching'&&c.previousAssignmentVerified===true)state='reassigning';
 const vehicle=c.vehicleVerified===true&&['moto','car','bike','van','utility','truck','walking'].includes(c.vehicle)?c.vehicle:null;
 if(!['courier_on_way','in_delivery'].includes(state)||!id(order.driverId))return {...card('lalamove',state,vehicle),cancellationObserved:order.status==='CANCELED',...(state==='attention'?{occurrence:'delivery_issue'}:{})};
 const response=await lalaGet(c,path+'/drivers/'+order.driverId,fetcher,now,true);
 if(response===null)return card('lalamove',state,vehicle);
 const d=response?.data;if(d?.driverId!==order.driverId)throw Error('invalid_response');
 // Re-read order to ensure the driver was not replaced between the two calls.
 const latest=(await lalaGet(c,path,fetcher,now))?.data;
 if(latest?.orderId!==order.orderId||latest.driverId!==order.driverId||latest.status!==order.status)return card('lalamove','checking',vehicle);
 return card('lalamove',state,vehicle,driver(d.driverId,d.name,d.plateNumber,vehicle));
}
