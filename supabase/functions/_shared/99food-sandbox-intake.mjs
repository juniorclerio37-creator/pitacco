// Sandbox intake coordinator. Source is the existing authenticated, encrypted
// inbox, not a browser or a webhook payload accepted directly by this module.
// The mapping functions are the already homologated VPS V3/V5/V8 modules.
// Nothing here enables the receiver, renews credentials or confirms an order.
import {normalize99FoodOrder,exactId} from './99food-order-core.mjs';
import {planSandboxAdmission} from './99food-sandbox-admission-plan.mjs';
import {dispatchFacts} from './99food-sandbox-reconcile.mjs';
const fail=code=>{throw Error(code)};
const allowedBlockers=new Set(['operational_admission_unverified','financial_gross_and_fee_contract_unverified']);
function eventOrderId(d){
 if(!d||typeof d!=='object'||Array.isArray(d))fail('invalid_event');
 const id=exactId(d.order_id??d.order_info?.order_id);
 if(d.order_id!=null&&d.order_info?.order_id!=null&&exactId(d.order_info.order_id)!==id)fail('event_order_conflict');
 return id;
}
function requireTestOrder(response,scope){
 const order=normalize99FoodOrder(response,scope);
 if(response.data?.is_test!==1&&response.data?.is_test!==true)fail('provider_test_marker_required');
 return order;
}
export async function processSandboxNewOrder({pilotScope,event},deps){
 if(deps.enabled!==true||pilotScope?.environment!=='sandbox')return {status:'disabled'};
 if(event?.event_type!=='orderNew'||event.disposition!=='quarantined'||event.store_id!==pilotScope.storeId||event.app_id!==pilotScope.appId||event.app_shop_id!==pilotScope.appShopId||event.revision!==pilotScope.revision||!/^[1-9]\d{0,18}$/.test(event.id)||!/^[a-f0-9]{64}$/i.test(event.digest))fail('event_scope_mismatch');
 const now=deps.now?.()??Date.now()/1000, ts=Number(event.event_timestamp);
 if(!Number.isSafeInteger(ts)||ts>now+30||now-ts>250)return {status:'expired'};
 // decryptEvent verifies AES-GCM scope and event digest as authenticated data.
 const payload=await deps.decryptEvent(pilotScope,event);
 const orderId=eventOrderId(payload);
 if(orderId===pilotScope.appId||orderId===pilotScope.shopId)fail('invalid_order_id');
 const scope={...pilotScope,orderId};
 const existing=await deps.findExisting(scope);
 if(existing==='matching')return {status:'duplicate'};
 if(existing!=='none')return {status:'review'};
 const response=await deps.detail(scope);
 const order=requireTestOrder(response,scope);
 if(order.terminal)return {status:'terminal'};
 if(order.status!==100||order.mode!=='own')return {status:'review'};
 const mapped=deps.receiptAdapter(deps.buildImportPreviewV3(response,scope));
 const verified=deps.validateValues(response.data,mapped);
 if(!Array.isArray(verified?.blockers)||verified.blockers.some(x=>!allowedBlockers.has(x)))return {status:'review'};
 const plan=planSandboxAdmission(scope,verified);
 if(plan.order.gross<=0||plan.order.receipt.subtotal<=0)fail('invalid_amount');
 const receipt={...plan.order.receipt,provider_status:100,provider_sandbox:true,provider_settlement_unverified:true,provider_admission_origin:'authenticated_webhook'};
 // Requery immediately before committing. Never infer acceptance from a push.
 const freshResponse=await deps.detail(scope);
 const fresh=requireTestOrder(freshResponse,scope);
 if(fresh.terminal)return {status:'terminal'};
 if(fresh.status!==100||fresh.mode!=='own')return {status:'review'};
 // Trusted adapter must atomically validate inbox identity, account/enrollment,
 // commercial gate, financial base and payment contract, duplicate IDs and
 // isolation from physical devices; never enqueue acceptance in this method.
 const facts=dispatchFacts(freshResponse,scope);
 if(facts&&(facts.latitude!==null||facts.deliver_by!==null))receipt.provider_dispatch=facts;
 const result=await deps.admit({scope,eventId:event.id,digest:event.digest,order:{...plan.order,receipt},commissionBaseCents:verified.commission_base_cents});
 if(!['admitted','duplicate','review'].includes(result?.status))fail('admission_unconfirmed');
 return {status:result.status};
}
