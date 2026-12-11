// Accept only exact scoped provider detail. No synthesized GPS or deadline.
import {normalize99FoodOrder} from './99food-order-core.mjs';
import {sandboxRequestId} from './99food-sandbox-admission-plan.mjs';
const fail=code=>{throw Error(code)};
const field=(d,k)=>{const a=d[k],b=d.order_info?.[k];if(a!=null&&b!=null&&JSON.stringify(a)!==JSON.stringify(b))fail('conflicting_'+k);return a??b;};
export function dispatchFacts(response,scope,now=Date.now()){
 if(response?.data?.is_test!==true&&response?.data?.is_test!==1)fail('provider_test_marker_required');
 const order=normalize99FoodOrder(response,scope);
 if(order.mode!=='own'||order.terminal)return null;
 const a=field(response.data,'receive_address'),lat=a?.poi_lat,lng=a?.poi_lng,eta=field(response.data,'expected_arrived_eta');
 // An ETA can only be used if it is an absolute epoch in seconds within
 // a plausible active-order horizon. Never reinterpret a duration as a date.
 const valid=Number.isFinite(lat)&&Number.isFinite(lng)&&Math.abs(lat)<=90&&Math.abs(lng)<=180&&(lat!==0||lng!==0);
 const deadline=Number.isSafeInteger(eta)&&eta*1000>now&&eta*1000<=now+86400000?new Date(eta*1000).toISOString():null;
 return {latitude:valid?lat:null,longitude:valid?lng:null,coordinate_type:typeof a?.coordinate_type==='string'?a.coordinate_type.slice(0,64):null,deliver_by:deadline};
}
export async function reconcileOfficial({scope,local},deps){
 if(local?.store_id!==scope.storeId||local?.source!=='99food'||local.request_id!==sandboxRequestId(scope)
 ||local.receipt?.provider_sandbox!==true||local.receipt?.is_test!==true||local.receipt?.test!==true||local.receipt?.environment!=='sandbox'||local.receipt?.logistics!=='loja'||local.receipt?.external_order_id!==scope.orderId||!['pending','accepted'].includes(local.status))fail('scope_mismatch');
 const read=async()=>{const response=await deps.detail(scope);if(response?.data?.is_test!==true&&response?.data?.is_test!==1)fail('provider_test_marker_required');const official=normalize99FoodOrder(response,scope);if(official.mode!=='own')fail('mode_mismatch');return {response,official};};
 const first=await read();
 if(first.official.state==='cancelled'){
  const fresh=await read();if(fresh.official.state!=='cancelled'||fresh.official.status!==first.official.status)return {status:'review'};
  return await deps.cancel({scope,local,providerStatus:fresh.official.status,observedAt:new Date().toISOString()});
 }
 if(first.official.terminal||first.official.status!==local.receipt.provider_status)return {status:'review'};
 const facts=dispatchFacts(first.response,scope);
 if(!facts)return {status:'review'};
 return await deps.updateFacts({scope,local,facts});
}
