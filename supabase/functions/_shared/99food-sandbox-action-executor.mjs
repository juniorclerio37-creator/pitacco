// Trusted-worker orchestration only. No client access or implicit DB privileges.
// The adapter must implement authorization, a durable order-scoped reservation,
// authenticated provider reads and an atomic, scoped local commit.
import { normalize99FoodOrder, plan99FoodOrderAction } from './99food-order-core.mjs';
import { sandboxRequestId } from './99food-sandbox-admission-plan.mjs';
const fail = code => { throw Error(code); };
const uuid = x => typeof x === 'string' && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(x);
const supported = new Set(['confirm','ready','verify_code','cancel']);
function verifyLocal(scope, local, action) {
 if (!local || !uuid(local.id) || local.store_id !== scope.storeId || local.source !== '99food'
 || local.request_id !== sandboxRequestId(scope)
 || local.receipt?.is_test !== true || local.receipt?.test !== true
 || local.receipt?.provider_sandbox !== true || local.receipt?.environment !== 'sandbox'
 || local.receipt?.external_order_id !== scope.orderId || local.receipt?.logistics !== 'loja') fail('local_scope_mismatch');
 const state = local.receipt.provider_status;
 if(action==='cancel'&&!((state===100&&local.status==='pending'&&local.preparation_status==='preparing')||(state===200&&local.status==='accepted'&&(local.preparation_status==='preparing'||(local.preparation_status==='ready'&&local.receipt.provider_ready_at_status_200===true)))||([400,500].includes(state)&&local.status==='accepted'&&local.preparation_status==='ready')))fail('local_state_blocked');
 if (action === 'confirm' && !(local.status === 'pending' && state === 100)) fail('local_state_blocked');
 if (action === 'ready' && !(local.status === 'accepted' && local.preparation_status === 'preparing' && state === 200)) fail('local_state_blocked');
 if (action === 'verify_code' && !(local.status === 'accepted' && local.preparation_status === 'ready' && [400,500].includes(state))) fail('local_state_blocked');
}
function official(response,scope) {
 if (response?.data?.is_test !== true && response?.data?.is_test !== 1) fail('provider_test_marker_required');
 const order = normalize99FoodOrder(response,scope);
 if (order.mode !== 'own') fail('unsupported_mode');
 return order;
}
// Only trusted server adapters may call this. The delivery-code value is sent
// directly to the provider, never included in the reservation or committed evidence.
// Reservation must be durable before send; on ambiguous responses never resend.
export async function executeSandboxAction({scope,localId,actorId,action,code,reasonId,reason,automatic=false,readyRequires200=false}, adapter) {
 if (scope?.environment !== 'sandbox' || !uuid(localId) || !(uuid(actorId)&&automatic===false||actorId===null&&automatic===true&&action==='confirm') || !supported.has(action)) fail('invalid_request');
 if (action === 'verify_code' && (typeof code !== 'string' || !/^\d{4}$/.test(code))) fail('invalid_code_format');
 const local = await adapter.authorizeAndLoad({scope,localId,actorId,action});
 if (local?.id !== localId) fail('local_scope_mismatch');
 verifyLocal(scope,local,action);
 const before = official(await adapter.detail(scope),scope);
 if(action==='cancel'&&before.status!==local.receipt.provider_status)fail('provider_state_conflict');
 const plan = plan99FoodOrderAction(before,action,action==='verify_code'?{code}:action==='cancel'?{reasonId,reason}:{});
 if(action==='cancel'&&(plan.parameters.reason?.length??0)>200)fail('invalid_reason');
 const reservation = await adapter.reserve({scope,localId,actorId,action,expectedLocalState:local.receipt.provider_status,expectedProviderState:before.status});
 if (!reservation?.acquired || !uuid(reservation.id)) return {status:'reconciliation_required'};
 const evidence = {scope,localId,action,reservationId:reservation.id};
 let ack;
 try {
  if(automatic){if(typeof adapter.beforeAutomaticSend!=='function'||await adapter.beforeAutomaticSend({scope,localId,actorId,action})!==true)fail('automatic_policy_changed');}
  ack = await adapter.send(scope,plan);
 } catch {
  await adapter.record({...evidence,state:'unconfirmed'});
  return {status:'reconciliation_required'};
 }
 if (ack?.httpOk !== true || ack.errno !== 0 || (['confirm','cancel'].includes(action) && ack.data !== true)) {
  // The sandbox negative-code pilot returned errno 12040 while the order
  // stayed active. Require a fresh scoped read and a durable rejection record.
  // No other error or ambiguous result releases the reservation.
  if(action==='verify_code' && ack?.httpOk===true && ack.errno===12040 && typeof adapter.rejectInvalidCode==='function'){
   let current;
   try{current=official(await adapter.detail(scope),scope)}catch{/* uncertain */}
   if(current && current.status===before.status && [400,500].includes(current.status)){
    const recorded=await adapter.rejectInvalidCode({...evidence,providerErrno:12040,providerStatus:current.status});
    if(recorded===true)return {status:'invalid_code'};
   }
  }
  await adapter.record({...evidence,state:'rejected_or_uncertain',providerErrno:Number.isSafeInteger(ack?.errno)?ack.errno:null});
  return {status:'reconciliation_required'};
 }
 await adapter.record({...evidence,state:'api_acknowledged'});
 let after;
 try { after = official(await adapter.detail(scope),scope); } catch {
  // Preserve a durable positive PIN acknowledgement for a later GET-only recovery.
  if(action!=='verify_code')await adapter.record({...evidence,state:'unconfirmed'});
  return {status:'reconciliation_required'};
 }
 const expected = action==='confirm'?[200]:action==='ready'?(readyRequires200===true?[200,400,500]:[400,500]):[600];
 if (action==='cancel'?after.state!=='cancelled':!expected.includes(after.status)) {
  if(action!=='verify_code')await adapter.record({...evidence,state:'unconfirmed',providerStatus:after.status});
  return {status:'reconciliation_required'};
 }
 // Commit must revalidate the reservation and local row, atomically. Ready
 // is supported by the acknowledged ready action and fresh detail, not by
 // status 400 alone. It does not imply actual pickup or arrival.
 const transition = action==='confirm'?{status:'accepted',preparation_status:'preparing'}:
  action==='ready'?{status:'accepted',preparation_status:'ready'}:
  action==='cancel'?{status:'cancelled',preserveCustody:true,refundReviewRequired:true}:
  {deliveryCompletion:'provider_verified_code'};
 const done = await adapter.commit({...evidence,actorId,providerStatus:after.status,transition,
  expectedLocalState:local.receipt.provider_status,expectedProviderState:before.status});
 if (done !== true) return {status:'reconciliation_required'};
 return {status:'confirmed',providerStatus:after.status};
}
