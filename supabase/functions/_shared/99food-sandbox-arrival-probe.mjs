// Opt-in single-order sandbox experiment. No GPS in the info phase.
// Never infer an arrival from errno=0, and never update order/custody state.
import {exactId,normalize99FoodOrder} from './99food-order-core.mjs';
import {createSandboxCredentialReader} from './99food-sandbox-preparation-adapter.mjs';
import {createSandboxTransport} from './99food-sandbox-transport.mjs';
import {createSandboxLogisticsTransport,planSandboxLogistics} from './99food-sandbox-logistics.mjs';
const uuid=x=>typeof x==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(x);
function identity(c){
 const full=typeof c?.name==='string'?c.name.trim().replace(/\s+/g,' '):'';
 const parts=full.split(' ');
 let phone=typeof c?.phone==='string'?c.phone.replace(/[()\s.-]/g,''):'';
 if(/^\+55\d{10,11}$/.test(phone))phone=phone.slice(3);
 else if(/^55\d{10,11}$/.test(phone))phone=phone.slice(2);
 if(parts.length<2||!/^\d{10,11}$/.test(phone))throw Error('courier_identity_incomplete');
 return {courier_name:full,courier_first_name:parts[0],courier_last_name:parts.slice(1).join(' '),courier_phone_code:'+55',courier_phone:phone};
}
function observed(raw,scope){
 if(raw?.data?.is_test!==true&&raw?.data?.is_test!==1)throw Error('provider_test_marker_required');
 const x=normalize99FoodOrder(raw,scope);if(x.mode!=='own')throw Error('provider_mode_mismatch');return x.status;
}
export async function processArrivalProbe({enabled=false,pilotScope,query,getMasterKey,fetchImpl,method='info'}){
 if(enabled!==true||pilotScope?.environment!=='sandbox'||!uuid(pilotScope.storeId)||!['info','pretrack'].includes(method)||typeof query!=='function'||typeof getMasterKey!=='function')throw Error('arrival_probe_disabled');
 const {rows}=await query('SELECT pitacco_private.food99_arrival_probe_candidate($1::uuid,$2) AS candidate',[pilotScope.storeId,method]);
 let state=rows[0]?.candidate;
 if(state==null)return {status:'idle'};
 const external=state.order?.receipt?.external_order_id;
 if(typeof external!=='string'||exactId(external)!==external||!uuid(state.delivery?.id)||!uuid(state.courier?.id)||state.order?.store_id!==pilotScope.storeId)throw Error('arrival_probe_scope');
 const scope={...pilotScope,orderId:external},phase=state.probePhase;
 const {getToken}=createSandboxCredentialReader({query,pilotScope:scope,getMasterKey});
 const detail=createSandboxTransport({getToken,...(fetchImpl?{fetchImpl}:{})});
 let credential,plan,before;
 try{
  const raw=await detail.detail(scope);before=observed(raw,scope);
  if(method==='info')state={...state,courier:{...state.courier,provider_info:identity(state.courier)}};
  plan=planSandboxLogistics({scope,state,provider:raw,action:method});
  credential=await getToken(scope);
 }catch{return {status:'probe_deferred'};}
 const {rows:claimed}=await query('SELECT pitacco_private.food99_claim_arrival_probe($1::uuid,$2::uuid,$3::uuid,$4,$5,$6::integer,$7,$8::bigint,$9::bigint) AS id',[scope.storeId,state.delivery.id,state.courier.id,phase,method,before,credential.cacheFingerprint,credential.expiration,method==='pretrack'?state.coordinate.timestamp:null]);
 const id=claimed[0]?.id;if(!uuid(id))return {status:'probe_deferred'};
 const transport=createSandboxLogisticsTransport({enabled:true,getToken:async()=>credential,...(fetchImpl?{fetchImpl}:{})});
 let ack=null,after=null,outcome='uncertain';
 try{
  ack=await transport.send(scope,plan);
  if(ack?.httpOk===true&&ack.errno===0){
   after=observed(await detail.detail(scope),scope);outcome='observed';
  }else if(ack?.httpOk===true&&Number.isSafeInteger(ack.errno))outcome='rejected';
 }catch{/* No retry. Durable reservation remains. */}
 const {rows:record}=await query('SELECT pitacco_private.food99_record_arrival_probe($1::uuid,$2,$3::integer,$4::integer) AS ok',[id,outcome,Number.isSafeInteger(ack?.errno)?ack.errno:null,after]);
 return {status:record[0]?.ok===true?'probe_'+outcome:'probe_unconfirmed',phase,method,before,after};
}
