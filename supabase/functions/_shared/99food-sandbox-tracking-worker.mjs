// Sandbox only; private serialized worker. Never log coordinates or identity.
import {createSandboxCredentialReader} from './99food-sandbox-preparation-adapter.mjs';
import {createSandboxTransport} from './99food-sandbox-transport.mjs';
import {createSandboxLogisticsTransport,planSandboxLogistics} from './99food-sandbox-logistics.mjs';
import {exactId,normalize99FoodOrder} from './99food-order-core.mjs';
const uuid=x=>typeof x==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(x);
export async function processTrackingSample({enabled=false,pilotScope,query,getMasterKey,fetchImpl}){
 if(enabled!==true||pilotScope?.environment!=='sandbox'||!uuid(pilotScope.storeId)||typeof query!=='function'||typeof getMasterKey!=='function')throw Error('tracking_worker_disabled');
 const {rows}=await query('SELECT pitacco_private.food99_tracking_candidate($1::uuid) AS candidate',[pilotScope.storeId]);
 const state=rows[0]?.candidate;
 if(state==null)return {status:'idle'};
 const external=state.order?.receipt?.external_order_id;
 if(typeof external!=='string'||exactId(external)!==external||!uuid(state.delivery?.id)||state.order?.store_id!==pilotScope.storeId)throw Error('tracking_scope');
 const scope={...pilotScope,orderId:external};
 const {getToken}=createSandboxCredentialReader({query,pilotScope:scope,getMasterKey});
 const detail=createSandboxTransport({getToken,...(fetchImpl?{fetchImpl}:{})});
 let credential,plan,before;
 try{
  const provider=await detail.detail(scope);
  before=normalize99FoodOrder(provider,scope).status;
  plan=planSandboxLogistics({scope,state,provider,action:'track'});
  credential=await getToken(scope);
 }catch{return {status:'tracking_deferred'};}
 const {rows:claimed}=await query('SELECT pitacco_private.food99_claim_tracking_sample($1::uuid,$2::uuid,$3::bigint) AS ok',[scope.storeId,state.delivery.id,state.coordinate.timestamp]);
 if(claimed[0]?.ok!==true)return {status:'tracking_deferred'};
 // A single attempt for this fresh sample. New GPS samples may be forwarded
 // next cycle, never replay this sample after ambiguous transport.
 const transport=createSandboxLogisticsTransport({enabled:true,getToken:async()=>credential,...(fetchImpl?{fetchImpl}:{})});
 try{
  const ack=await transport.send(scope,plan);
  if(ack?.httpOk!==true||ack.errno!==0)return {status:'tracking_unconfirmed'};
  if(state.arrivalProbe===true){
   try{
    const response=await detail.detail(scope);
    if(response?.data?.is_test!==true&&response?.data?.is_test!==1)return {status:'tracking_arrival_unconfirmed'};
    const after=normalize99FoodOrder(response,scope);
    if(after.mode!=='own')return {status:'tracking_arrival_unconfirmed'};
    if(before===400&&after.status===500)return {status:'tracking_arrival_400_to_500'};
    if(after.status===500)return {status:'tracking_arrival_500_observed'};
    if(after.status===400)return {status:'tracking_arrival_400_observed'};
    return {status:'tracking_arrival_unconfirmed'};
   }catch{return {status:'tracking_arrival_unconfirmed'};}
  }
  return {status:'tracking_sent'};
 }catch{return {status:'tracking_unconfirmed'};}
}
