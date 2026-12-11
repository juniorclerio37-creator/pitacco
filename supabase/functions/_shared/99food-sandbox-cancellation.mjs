// Reconcile authenticated cancellation notifications with a fresh provider read.
// Never call a cancellation POST, infer refunds, or overwrite completed orders.
import {exactId,normalize99FoodOrder} from './99food-order-core.mjs';
import {sandboxRequestId} from './99food-sandbox-admission-plan.mjs';
import {syncPreview} from './99food-sync-preview.mjs';
const fail=x=>{throw Error(x)};
export async function processSandboxCancellation({pilotScope,event},deps){
 if(deps.enabled!==true||pilotScope?.environment!=='sandbox')return {status:'disabled'};
 if(event?.event_type!=='orderCancel'||event.disposition!=='quarantined'||event.store_id!==pilotScope.storeId||event.app_id!==pilotScope.appId||event.app_shop_id!==pilotScope.appShopId||event.revision!==pilotScope.revision||!/^[1-9]\d{0,18}$/.test(event.id)||!/^[a-f0-9]{64}$/i.test(event.digest))fail('event_scope_mismatch');
 const now=deps.now?.()??Date.now()/1000,ts=Number(event.event_timestamp);
 if(!Number.isSafeInteger(ts)||ts>now+30)return {status:'review'};
 const payload=await deps.decryptEvent(pilotScope,event);
 const orderId=exactId(payload?.order_id??payload?.order_info?.order_id);
 if(payload?.order_id!=null&&payload?.order_info?.order_id!=null&&exactId(payload.order_info.order_id)!==orderId)fail('event_order_conflict');
 if(orderId===pilotScope.appId||orderId===pilotScope.shopId)fail('invalid_order_id');
 const scope={...pilotScope,orderId};
 const local=await deps.loadLocal(scope,sandboxRequestId(scope));
 if(!local)return {status:'review'};
 if(local.store_id!==scope.storeId||local.source!=='99food'||local.request_id!==sandboxRequestId(scope)||local.receipt?.is_test!==true||local.receipt?.test!==true||local.receipt?.provider_sandbox!==true||local.receipt?.environment!=='sandbox'||local.receipt?.external_order_id!==orderId||local.receipt?.logistics!=='loja')fail('local_scope_mismatch');
 const response=await deps.detail(scope);
 if(response?.data?.is_test!==true&&response?.data?.is_test!==1)fail('provider_test_marker_required');
 const order=normalize99FoodOrder(response,scope);
 const plan=syncPreview(order,{...scope,mode:'own',providerStatus:local.receipt.provider_status},{freshOfficialRead:true,authenticatedEventType:'orderCancel'});
 if(order.state!=='cancelled')return {status:'review'};
 if(plan.action==='noop'&&local.status==='cancelled')return {status:'duplicate'};
 if(plan.action!=='cancel_via_existing_flow'||local.preparation_status==='completed'||!['pending','accepted'].includes(local.status))return {status:'review'};
 const result=await deps.commitCancellation({scope,eventId:event.id,digest:event.digest,localId:local.id,requestId:local.request_id,expectedStatus:local.receipt.provider_status,providerStatus:order.status});
 if(!['cancelled','duplicate','review'].includes(result?.status))fail('cancel_commit_unconfirmed');
 return {status:result.status};
}
