// Courier endpoint orchestration; no PIN is stored or logged.
import {executeSandboxAction} from './99food-sandbox-action-executor.mjs';
import {createSandboxPreparationAdapter} from './99food-sandbox-preparation-adapter.mjs';
const uuid=x=>typeof x==='string'&&/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(x);
const validContext=(c,s)=>c?.status==='ready'&&c.store_id===s.storeId&&uuid(c.order_id)&&typeof c.external_order_id==='string'&&/^[1-9][0-9]{0,18}$/.test(c.external_order_id);
export async function verifySandboxCourier({deliveryId,code,authorization},deps){
 if(deps.enabled!==true||deps.pilotScope?.environment!=='sandbox')return {status:'disabled'};
 if(!uuid(deliveryId)||typeof code!=='string'||!/^\d{4}$/.test(code)||typeof authorization!=='string')return {status:'invalid_request'};
 const actorId=await deps.validateActor(authorization);
 if(!uuid(actorId))return {status:'denied'};
 const initial=await deps.lookupContext(authorization,deliveryId);
 if(initial?.status==='confirmed')return {status:'confirmed'};
 if(!validContext(initial,deps.pilotScope))return {status:'denied'};
 const scope={...deps.pilotScope,orderId:initial.external_order_id};
 const authorize=async input=>{
  if(input.actorId!==actorId||input.localId!==initial.order_id||input.deliveryId!==deliveryId||input.action!=='verify_code')return false;
  const current=await deps.lookupContext(authorization,deliveryId);
  return validContext(current,scope)&&current.order_id===initial.order_id&&current.external_order_id===initial.external_order_id;
 };
 const adapter=createSandboxPreparationAdapter({query:deps.query,pilotScope:scope,enabled:true,getMasterKey:deps.getMasterKey,authorize,legacyJournalExists:deps.legacyJournalExists,fetchImpl:deps.fetchImpl,courierDeliveryId:deliveryId});
 const result=await executeSandboxAction({scope,localId:initial.order_id,actorId,action:'verify_code',code},adapter);
 return {status:result.status};
}
