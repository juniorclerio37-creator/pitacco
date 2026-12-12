// Courier endpoint orchestration; no PIN is stored or logged.
import {executeSandboxAction} from './99food-sandbox-action-executor.mjs';
import {normalize99FoodOrder} from './99food-order-core.mjs';
import {sandboxRequestId} from './99food-sandbox-admission-plan.mjs';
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
 // Only a failure before entering reserve is known to have sent no PIN.
 // Once reserve starts, keep the conservative recovery contract.
 let phase='preflight';
 let reservedPhase=false;
 for(const name of ['authorizeAndLoad','detail','reserve','send','record','rejectInvalidCode','commit']){
  const original=adapter[name];
  if(typeof original!=='function')continue;
  adapter[name]=async(...args)=>{
   phase=name;
   if(name==='reserve')reservedPhase=true;
   return original(...args);
  };
 }
 try{
  const result=await executeSandboxAction({scope,localId:initial.order_id,actorId,action:'verify_code',code},adapter);
  return {status:result.status};
 }catch(e){
  const safe=new Set(['sandbox_account_or_token_unavailable','token_expired','token_decryption_failed','provider_detail_unavailable','provider_test_marker_required','unsupported_mode','provider_state_conflict','local_state_blocked','local_scope_mismatch','not_authorized','order_not_found','account_scope_mismatch']);
  const reason=safe.has(e?.message)?e.message:/^[0-9A-Z]{5}$/.test(e?.code??'')?e.code:'other';
  // Never log exception text, SQL parameters, credentials or PIN.
  console.warn('99FOOD_PIN_FAILURE',JSON.stringify({phase,reason}));
  // Exact server-side guard rejection rolls back the reservation before any PIN POST.
  if(!reservedPhase||(phase==='reserve'&&e?.code==='55000'&&e?.message==='99FOOD_TOKEN_UNAVAILABLE'))return {status:'not_sent'};
  throw e;
 }
}

// Recovery never transmits the PIN. An exact, durable positive acknowledgement
// is mandatory: provider status 600 alone is not proof of this courier's action.
export async function recoverSandboxCourier({deliveryId,authorization},deps){
 if(deps.enabled!==true||deps.pilotScope?.environment!=='sandbox')return {status:'disabled'};
 if(!uuid(deliveryId)||typeof authorization!=='string')return {status:'invalid_request'};
 const actorId=await deps.validateActor(authorization);
 if(!uuid(actorId))return {status:'denied'};
 const initial=await deps.lookupContext(authorization,deliveryId);
 if(initial?.status==='confirmed')return {status:'confirmed'};
 if(!validContext(initial,deps.pilotScope))return {status:'denied'};
 const scope={...deps.pilotScope,orderId:initial.external_order_id};
 const result=await deps.query("SELECT j.id::text AS id,(j.request_id=$3::uuid AND j.provider_order_id=$4 AND j.actor_id=$5::uuid AND j.state='api_acknowledged' AND j.provider_errno=0 AND j.acknowledged_at IS NOT NULL AND EXISTS(SELECT 1 FROM pitacco_private.food99_delivery_reservations r JOIN public.deliveries d ON d.id=r.delivery_id AND d.courier_id=r.courier_id AND d.order_id=j.order_id AND d.store_id=j.store_id WHERE r.journal_id=j.id AND r.delivery_id=$6::uuid)) AS recoverable FROM pitacco_private.food99_action_journal j WHERE j.store_id=$1::uuid AND j.order_id=$2::uuid AND j.action='verify_code' AND j.state NOT IN ('invalid_code','superseded_cancelled') LIMIT 2",[scope.storeId,initial.order_id,sandboxRequestId(scope),scope.orderId,actorId,deliveryId]);
 if(result.rows.length===0)return {status:'ready'};
 if(result.rows.length!==1||!uuid(result.rows[0]?.id)||result.rows[0].recoverable!==true)return {status:'reconciliation_required'};
 const authorize=async input=>{
  if(input.actorId!==actorId||input.localId!==initial.order_id||input.deliveryId!==deliveryId||input.action!=='verify_code')return false;
  const current=await deps.lookupContext(authorization,deliveryId);
  return validContext(current,scope)&&current.order_id===initial.order_id&&current.external_order_id===initial.external_order_id;
 };
 try{
  const adapter=createSandboxPreparationAdapter({query:deps.query,pilotScope:scope,enabled:true,getMasterKey:deps.getMasterKey,authorize,legacyJournalExists:async()=>true,fetchImpl:deps.fetchImpl,courierDeliveryId:deliveryId});
  const response=await adapter.detail(scope);
  if(response?.data?.is_test!==true&&response?.data?.is_test!==1)return {status:'reconciliation_required'};
  const official=normalize99FoodOrder(response,scope);
  if(official.mode!=='own'||official.status!==600)return {status:'reconciliation_required'};
  const committed=await adapter.commit({scope,localId:initial.order_id,actorId,action:'verify_code',reservationId:result.rows[0].id,providerStatus:600});
  if(committed)return {status:'confirmed'};
  // Another request may have committed the same reservation meanwhile.
  if((await deps.lookupContext(authorization,deliveryId))?.status==='confirmed')return {status:'confirmed'};
 }catch{/* A failed read or commit is not authorization to send a PIN again. */}
 return {status:'reconciliation_required'};
}
