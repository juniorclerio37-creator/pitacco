// Internal sandbox 99Entrega cancellation. Token resolver must bind the
// credential to the exact verified test account; no merchant/browser endpoint.
import {query99EntregaDelivery} from './integration-99entrega-reconciliation.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(v);
const id=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{1,160}$/.test(v);
export function create99EntregaCancelRunner({rpc,getToken,fetcher}={}){
 if(typeof rpc!=='function'||typeof getToken!=='function'||typeof fetcher!=='function')throw Error('invalid_runner');
 return async function run(intentId){
  if(!uuid(intentId))throw Error('invalid_intent');
  const c=await rpc('pitacco_99entrega_test_cancel_context',{p_intent:intentId});
  if(c?.intentId!==intentId||!uuid(c.reservationId)||!uuid(c.accountId)||!id(c.externalOrderId)||!id(c.orderId)||c.environment!=='sandbox'||c.environmentVerified!==true||!Number.isSafeInteger(c.revision)||c.revision<1)throw Error('intent_unavailable');
  const token=await getToken(c);
  if(token?.accountId!==c.accountId||!Number.isSafeInteger(c.credentialRevision)||c.credentialRevision<1||token.credentialRevision!==c.credentialRevision||token.environment!=='sandbox'||token.environmentVerified!==true)throw Error('credential_scope_mismatch');
  const detail=await query99EntregaDelivery({...c,accessToken:token.accessToken},{fetcher});
  // The replacement ID can change. Never use an old courier status as proof
  // that the newest courier has not collected. The stable external ID is used.
  if(detail.replacementId!==null||!['finding','waiting'].includes(detail.status))throw Error('prepickup_not_confirmed');
  const p=await rpc('pitacco_99entrega_test_cancel_begin',{p_intent:intentId,p_preflight:{...detail,accountId:c.accountId,revision:c.revision}});
  if(p?.state!=='sending'||!uuid(p.permitId)||['intentId','reservationId','accountId','externalOrderId','orderId','revision','credentialRevision','environment','environmentVerified'].some(k=>p[k]!==c[k])||p.observedOrderId!==detail.orderId)throw Error('permit_mismatch');
  let state='uncertain';
  try{
   const r=await fetcher('https://entrega-api.99app.com/entrega/v1/order/cancel',{method:'POST',headers:{authorization:'Bearer '+token.accessToken,'content-type':'application/json',accept:'application/json'},body:JSON.stringify({external_order_id:c.externalOrderId}),redirect:'error',signal:AbortSignal.timeout(8000)});
   if(r.ok){const d=await r.json();if(d?.errno===0)state='cancellation_requested';else if(d?.errno===4001)state='cancellation_rejected';}
  }catch{/* Ambiguous network response; no retry. */}
  const saved=await rpc('pitacco_99entrega_test_cancel_finish',{p_intent:intentId,p_permit:p.permitId,p_state:state});
  if(saved?.committed!==true||saved.state!==state||saved.allowNewDispatch!==false)throw Error('cancel_persistence_unconfirmed');
  return {state,requiresReconciliation:true,allowNewDispatch:false};
 };
}

// Read-only confirmation, separate from sending. No automatic mutation retry.
export function create99EntregaCancelReconciler({rpc,getToken,fetcher}={}){
 if(typeof rpc!=='function'||typeof getToken!=='function'||typeof fetcher!=='function')throw Error('invalid_runner');
 return async function reconcile(intentId){
  if(!uuid(intentId))throw Error('invalid_intent');
  const c=await rpc('pitacco_99entrega_test_cancel_reconcile_context',{p_intent:intentId});
  if(c===null)return {state:'unavailable',allowNewDispatch:false};
  if(c?.intentId!==intentId||!uuid(c.reservationId)||!uuid(c.accountId)||!id(c.externalOrderId)||!id(c.observedOrderId)||c.environment!=='sandbox'||c.environmentVerified!==true||!Number.isSafeInteger(c.revision)||c.revision<1)throw Error('intent_unavailable');
  const token=await getToken(c);
  if(token?.accountId!==c.accountId||!Number.isSafeInteger(c.credentialRevision)||c.credentialRevision<1||token.credentialRevision!==c.credentialRevision||token.environment!=='sandbox'||token.environmentVerified!==true)throw Error('credential_scope_mismatch');
  const detail=await query99EntregaDelivery({...c,accessToken:token.accessToken},{fetcher});
  if(detail.orderId!==c.observedOrderId||detail.replacementId!==null||detail.status!=='canceled')return {state:'checking',allowNewDispatch:false};
  const saved=await rpc('pitacco_99entrega_test_cancel_reconcile_finish',{p_intent:intentId,p_evidence:{...detail,accountId:c.accountId,revision:c.revision}});
  if(saved?.committed!==true)return {state:'checking',allowNewDispatch:false};
  if(saved.state!=='cancellation_observed'||saved.allowNewDispatch!==false)throw Error('reconciliation_unconfirmed');
  return {state:'cancellation_observed',allowNewDispatch:false};
 };
}
