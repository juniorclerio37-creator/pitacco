// Private one-request worker; invoked by the VPS process, not by a browser.
// DB connection must be dedicated, trusted, and use autocommit for reservations.
// authorize must recheck the actor's current manager access, pilot and account.
// No auto-reclaim; any uncertain result is left for reconciliation.
import {normalize99FoodOrder} from './99food-order-core.mjs';
import {executeSandboxAction} from './99food-sandbox-action-executor.mjs';
import {createSandboxPreparationAdapter} from './99food-sandbox-preparation-adapter.mjs';
export async function processPreparationRequest({query,pilotScope,enabled=false,getMasterKey,authorize,legacyJournalExists,fetchImpl,localReadinessEnabled=false}){
 if(enabled!==true||pilotScope?.environment!=='sandbox'||typeof query!=='function'||typeof authorize!=='function')throw Error('worker_disabled');
 const {rows}=await query('SELECT pitacco_private.food99_claim_preparation($1::uuid) AS request',[pilotScope.storeId]);
 const r=rows[0]?.request;
 if(r==null)return {status:'idle'};
 let status='review',reservationStarted=false,reservationFinished=false,retryable=false;
 try{
  if(r.store_id!==pilotScope.storeId||!['confirm','ready','cancel'].includes(r.action))throw Error('request_scope');
  const {rows:orders}=await query("SELECT receipt->>'external_order_id' AS external_id FROM public.orders WHERE id=$1::uuid AND store_id=$2::uuid AND source='99food' AND receipt->'is_test'='true'::jsonb AND receipt->'provider_sandbox'='true'::jsonb LIMIT 2",[r.order_id,r.store_id]);
  if(orders.length!==1)throw Error('order_scope');
  const scope={...pilotScope,orderId:orders[0].external_id};
  const adapter=createSandboxPreparationAdapter({query,pilotScope:scope,enabled,getMasterKey,authorize,legacyJournalExists,fetchImpl});
  // Explicit experimental path only; no external Ready acknowledgement is
  // fabricated. The official behavior of Ready for own delivery must be
  // confirmed before activating the pilot.
  if(localReadinessEnabled===true&&r.action==='ready'){
   const {rows:pilot}=await query("SELECT EXISTS(SELECT 1 FROM pitacco_private.food99_departure_pilots p JOIN public.orders o ON o.store_id=p.store_id AND o.created_at>=p.cutover_at WHERE p.store_id=$1::uuid AND o.id=$2::uuid AND p.enabled) AS enabled",[scope.storeId,r.order_id]);
   if(pilot[0]?.enabled===true){
    const input={scope,localId:r.order_id,actorId:r.actor_id,action:'ready'};
    await adapter.authorizeAndLoad(input);
    if(await legacyJournalExists(input)!==false)throw Error('legacy_ready_journal');
    const response=await adapter.detail(scope);
    if(response?.data?.is_test!==true&&response?.data?.is_test!==1)throw Error('provider_test_marker_required');
    const official=normalize99FoodOrder(response,scope);
    if(official.mode!=='own'||official.status!==200)throw Error('local_ready_provider_state');
    const observed=Math.floor(Date.now()/1000);
    reservationStarted=true; // a DB timeout after the call is ambiguous
    const {rows:done}=await query('SELECT pitacco_private.food99_commit_local_ready($1::uuid,$2,$3::integer,to_timestamp($4::bigint)) AS ok',[r.id,scope.orderId,200,observed]);
    if(done[0]?.ok===true)return {status:'confirmed',providerReadyPending:true};
    throw Error('local_ready_not_committed');
   }
  }
  const reserve=adapter.reserve;
  adapter.reserve=async input=>{reservationStarted=true;const result=await reserve(input);reservationFinished=true;return result;};
  const result=await executeSandboxAction({scope,localId:r.order_id,actorId:r.actor_id,action:r.action,automatic:r.actor_id===null,...(r.action==='cancel'?{reasonId:r.cancel_reason_id,...(r.cancel_reason==null?{}:{reason:r.cancel_reason})}:{})},adapter);
  if(result.status==='confirmed')status='confirmed';
 }catch(e){
  // Only known pre-send failures may return to the queue. Never retry an
  // uncertain reservation or POST. The exact SQL guard rejects atomically.
  retryable=(!reservationStarted&&['sandbox_account_or_token_unavailable','token_expired','token_scope_or_expiration','provider_detail_unavailable'].includes(e?.message))||(reservationStarted&&!reservationFinished&&e?.code==='55000'&&e?.message==='99FOOD_TOKEN_UNAVAILABLE');
 }
 if(retryable){
  const {rows:retry}=await query('SELECT pitacco_private.food99_retry_unsent_preparation($1::uuid) AS ok',[r.id]);
  if(retry[0]?.ok===true)return {status:'queued_retry'};
 }
 const {rows:done}=await query('SELECT pitacco_private.food99_finish_preparation($1::uuid,$2) AS ok',[r.id,status]);
 if(done[0]?.ok!==true)return {status:'reconciliation_required'};
 return {status};
}
