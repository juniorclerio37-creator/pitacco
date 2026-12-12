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
 let result;
 try{
  const adapter=await createAdapter({scope,intent:i});
  result=await executeSandboxDispatch({scope,actorId:i.actor_id,deliveryId:i.delivery_id},adapter);
 }catch{
  // A crash or uncertain transport must never cause a second POST.
  return {status:'reconciliation_required'};
 }
 return result.status==='confirmed'?result:{status:'reconciliation_required'};
}
