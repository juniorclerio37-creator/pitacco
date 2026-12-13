// Staged queue consumer. No schedule, no activation, no real adapter here.
// The supplied trusted adapter must bind the token to the durable reservation
// and authorize current scope, custody and commercial access before sending.
import {executeSandboxDispatch} from './99food-sandbox-logistics.mjs';
import {exactId} from './99food-order-core.mjs';
const uuid=x=>typeof x==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(x);
export async function processDepartureIntent({enabled=false,pilotScope,query,createAdapter}){
 if(enabled!==true||pilotScope?.environment!=='sandbox'||!uuid(pilotScope.storeId)||typeof query!=='function'||typeof createAdapter!=='function')throw Error('departure_worker_disabled');
 const {rows}=await query('SELECT pitacco_private.food99_claim_departure($1::uuid) AS intent',[pilotScope.storeId]);
 const i=rows[0]?.intent;
 if(i==null)return {status:'idle'};
 if(!uuid(i.id)||i.store_id!==pilotScope.storeId||![i.order_id,i.delivery_id,i.actor_id].every(uuid)||typeof i.external_order_id!=='string'||exactId(i.external_order_id)!==i.external_order_id)throw Error('departure_intent_scope');
 const scope={...pilotScope,orderId:i.external_order_id};
 let result,reservationStarted=false,reservationFinished=false;
 try{
  const adapter=await createAdapter({scope,intent:i});
  const reserve=adapter.reserve.bind(adapter);
  adapter.reserve=async x=>{reservationStarted=true;const v=await reserve(x);reservationFinished=true;return v;};
  result=await executeSandboxDispatch({scope,actorId:i.actor_id,deliveryId:i.delivery_id},adapter);
 }catch(e){
  // Only a known no-send condition can be retried, and SQL independently
  // checks the absence of ANY dispatch journal. Never retry a timeout of a POST.
  const retryable=(!reservationStarted&&['sandbox_account_or_token_unavailable','token_expired','token_scope_or_expiration','provider_detail_unavailable'].includes(e?.message))
   ||(reservationStarted&&!reservationFinished&&e?.code==='55000'&&e?.message==='99FOOD_TOKEN_UNAVAILABLE');
  if(retryable){
   const {rows}=await query('SELECT pitacco_private.food99_retry_unsent_departure($1::uuid) AS ok',[i.id]);
   if(rows[0]?.ok===true)return {status:'queued_retry'};
  }
  return {status:'reconciliation_required'};
 }
 return result.status==='confirmed'?result:{status:'reconciliation_required'};
}
