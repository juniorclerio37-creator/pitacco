import {normalize99FoodOrder} from './99food-order-core.mjs';
// Pure sandbox projection. No transport, database writes, or authorization.
const cancelled=new Set([901,902,903,921,922,923,941,942,943,944,945,946,961,971,981]);
const rank=new Map([[100,0],[200,1],[400,2],[500,3],[600,4]]);
const id=v=>typeof v==='string'&&/^[1-9]\d{0,18}$/.test(v)&&BigInt(v)<=9223372036854775807n;
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(v);
const fail=x=>{throw Error(x)};
export function syncPreview(order,local,evidence={}){
 if(order?.environment!=='sandbox'||local?.environment!=='sandbox')fail('sandbox_required');
 if(!id(order.orderId)||order.orderId!==local.orderId||!id(order.shopId)||order.shopId!==local.shopId||order.appShopId!==local.appShopId||!uuid(local.storeId)||order.mode!==local.mode||!['own','platform','pickup'].includes(order.mode))fail('scope_mismatch');
 const s=order.status,old=local.providerStatus;
 if(!(rank.has(s)||cancelled.has(s))||!(rank.has(old)||cancelled.has(old)))fail('unknown_status');
 if(evidence.freshOfficialRead!==true)fail('fresh_read_required');
 const out=(action,extra={})=>({action,provider_status:s,operational_write_allowed:false,...extra});
 if(cancelled.has(old)||old===600){return s===old?out('noop'):out('review_terminal_conflict');}
 if(cancelled.has(s))return out('cancel_via_existing_flow',{return_policy:'delegate_existing_flow',collection:'none'});
 if(rank.get(s)<rank.get(old))return out('review_regression');
 if(s===600){
  if(order.mode==='own'){
   // These are trusted-worker prerequisites in the future adapter, not proof by themselves.
   const code=evidence.codeVerifiedByProvider===true;
   const finish=evidence.authenticatedEventType==='orderFinish';
   if(!code&&!finish)return out('review_completion_evidence');
   return out(code?'complete_verified_own':'reconcile_external_completion',{requires_private_evidence:true,never_fabricate_arrival:true,never_fabricate_code:true});
  }
  if(order.mode==='pickup'&&evidence.authenticatedEventType!=='orderFinish'&&evidence.pickupConfirmedByProvider!==true)return out('review_pickup_completion');
  return out('reconcile_provider_completion',{requires_private_evidence:true});
 }
 if(s===400||s===500){
  if(order.mode==='own')return out('sync_provider_state_only',{mark_ready:evidence.authenticatedEventType==='orderReady',never_infer_local_collection:true,never_infer_local_arrival:true});
  if(order.mode==='pickup')return out('review_pickup_state');
  return out('sync_platform_progress',{never_assign_own_courier:true});
 }
 if(s===200&&old===100)return out('confirm_acceptance');
 return out('noop');
}

export function syncFromOfficialDetail(response,scope,local,evidence){
 if(scope?.storeId!==local?.storeId)fail('store_mismatch');
 return syncPreview(normalize99FoodOrder(response,scope),local,evidence);
}
