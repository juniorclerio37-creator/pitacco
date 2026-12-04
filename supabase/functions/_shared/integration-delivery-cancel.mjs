// Staged sandbox cancellation contract. No default network transport, no
// production endpoint wiring and no release of any reservation or sale.
// begin/finish must be durable, trusted server-side operations before deployment.
import {lalamoveAccountFingerprint,lalamoveSignedRequest} from './integration-lalamove-merchant.mjs';
import {buildShippingRequest} from '../ifood-shipping/requests.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(v);
const id=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{1,160}$/.test(v);
const token=v=>typeof v==='string'&&v.length>0&&v.length<=8192&&!/\s/.test(v);
const providers=new Set(['99entrega','lalamove','uber-direct','ifood-shipping']);
const result=state=>({state,requiresReconciliation:true,allowNewDispatch:false});
function guard(c){
 if(c?.environment!=='sandbox'||c.environmentVerified!==true||c.syntheticFixtureVerified!==true||c.bindingVerified!==true||c.authorized!==true||c.custody!=='store'||c.custodyVerified!==true||!['searching','assigned','arrived','reassigning'].includes(c.status)||!providers.has(c.provider)||!uuid(c.intentId)||!uuid(c.dispatchId)||!uuid(c.storeId)||!uuid(c.orderId)||!id(c.providerOrderId)||!id(c.accountReference)||!Number.isSafeInteger(c.credentialRevision)||c.credentialRevision<1)throw Error('unverified_context');
}
async function prepare(c,fetcher,now){
 if(['lalamove','uber-direct'].includes(c.provider)&&c.possibleFeeAcknowledged!==true)throw Error('fee_confirmation_required');
 if(c.provider==='lalamove'){
  if(!/^\d{1,19}$/.test(c.providerOrderId)||await lalamoveAccountFingerprint(c.fields?.api_key,'sandbox')!==c.accountReference)throw Error('unverified_account');
  return async()=>{const r=await lalamoveSignedRequest(c.fields,'sandbox','DELETE','/v3/orders/'+c.providerOrderId,null,{fetcher,now});return r.status===204?'cancellation_requested':r.status===409?'cancellation_rejected':'uncertain'};
 }
 if(!token(c.accessToken)||c.tokenScope?.environment!=='sandbox'||c.tokenScope?.provider!==c.provider||c.tokenScope?.storeId!==c.storeId||c.tokenScope?.accountReference!==c.accountReference||c.tokenScope?.revision!==c.credentialRevision)throw Error('unverified_token');
 const post=(url,body)=>fetcher(url,{method:'POST',headers:{authorization:'Bearer '+c.accessToken,accept:'application/json',...(body?{'content-type':'application/json'}:{})},...(body?{body:JSON.stringify(body)}:{}),redirect:'error',signal:AbortSignal.timeout(8000)});
 if(c.provider==='99entrega'){
  if(!id(c.externalOrderId)||c.externalOrderBindingVerified!==true)throw Error('unverified_context');
  // The external ID follows provider-driven replacement; never guess a new ID.
  return async()=>{const r=await post('https://entrega-api.99app.com/entrega/v1/order/cancel',{external_order_id:c.externalOrderId});if(!r.ok)return 'uncertain';const d=await r.json();return d?.errno===0?'cancellation_requested':d?.errno===4001?'cancellation_rejected':'uncertain'};
 }
 if(c.provider==='uber-direct'){
  if(!uuid(c.accountReference)||!/^del_[A-Za-z0-9_-]+$/.test(c.providerOrderId)||c.providerLiveMode!==false)throw Error('unverified_context');
  return async()=>{const r=await post('https://api.uber.com/v1/customers/'+c.accountReference+'/deliveries/'+c.providerOrderId+'/cancel');if(!r.ok)return 'uncertain';const d=await r.json();return d?.id===c.providerOrderId&&d.live_mode===false&&d.status==='canceled'?'cancellation_requested':'uncertain'};
 }
 // Native iFood: only cancel driver search before acceptance.
 // Outside iFood: cancel only the separately bound POS shipping order.
 if(!uuid(c.providerOrderId))throw Error('unsupported_ifood_context');
 let req;
 if(c.shippingMode==='inside'){
  if(c.status!=='searching')throw Error('unsupported_ifood_context');
  req=buildShippingRequest('cancel_driver',{orderId:c.providerOrderId});
 }else if(c.shippingMode==='outside'){
  if(c.externalShippingBindingVerified!==true||c.salesChannel!=='POS'||c.possibleFeeAcknowledged!==true||typeof c.reasonCode!=='string'||!/^\d{1,8}$/.test(c.reasonCode))throw Error('unsupported_ifood_context');
  const reasonsReq=buildShippingRequest('reasons',{orderId:c.providerOrderId});
  const r=await fetcher('https://merchant-api.ifood.com.br'+reasonsReq.path,{method:'GET',headers:{authorization:'Bearer '+c.accessToken,accept:'application/json'},redirect:'error',signal:AbortSignal.timeout(8000)});
  if(!r.ok)throw Error('reasons_unavailable');
  req=buildShippingRequest('cancel',{orderId:c.providerOrderId,reasonCode:c.reasonCode,reasons:await r.json()});
 }else throw Error('unsupported_ifood_context');
 return async()=>{const r=await post('https://merchant-api.ifood.com.br'+req.path,req.body);return r.status===202?'cancellation_requested':'uncertain'};
}
export async function cancelPartnerSandbox(c,{begin,finish,fetcher,now=Date.now}={}){
 guard(c);
 if(typeof begin!=='function'||typeof finish!=='function'||typeof fetcher!=='function')throw Error('missing_trusted_runtime');
 const send=await prepare(c,fetcher,now);
 const permit=await begin(c.intentId);
 const keys=['intentId','dispatchId','storeId','orderId','provider','providerOrderId','accountReference','credentialRevision','environment'];
 if(permit?.state!=='sending'||!uuid(permit.permitId)||keys.some(k=>permit[k]!==c[k])||(c.provider==='99entrega'&&permit.externalOrderId!==c.externalOrderId)||(c.provider==='ifood-shipping'&&(permit.shippingMode!==c.shippingMode||(c.shippingMode==='outside'&&permit.reasonCode!==c.reasonCode)))||((['lalamove','uber-direct'].includes(c.provider)||c.shippingMode==='outside')&&permit.possibleFeeAcknowledged!==true)||permit.custody!=='store'||permit.custodyVerified!==true||permit.status!==c.status)throw Error('permit_mismatch');
 let state='uncertain';
 try{state=await send()}catch{/* lost response: do not retry */}
 const saved=await finish({intentId:c.intentId,permitId:permit.permitId,state});
 if(saved?.state!==state||saved?.committed!==true)throw Error('cancel_persistence_unconfirmed');
 return result(state);
}

// Bridge for the staged shared sandbox ledger. The caller must derive the
// context from a freshly verified provider read, not browser inputs.
export function sandboxCancelLedger(rpc,context){
 if(typeof rpc!=='function'||!['lalamove','uber-direct'].includes(context?.provider))throw Error('unsupported_ledger');
 const preflight=Object.fromEntries(['provider','providerOrderId','accountReference','credentialRevision','status','environment','custody','custodyVerified','bindingVerified'].map(k=>[k,context[k]]));
 return {
  begin:intentId=>rpc('pitacco_delivery_hub_sandbox_cancel_begin',{p_intent:intentId,p_preflight:preflight}),
  finish:({intentId,permitId,state})=>rpc('pitacco_delivery_hub_sandbox_cancel_finish',{p_intent:intentId,p_permit:permitId,p_state:state})
 };
}
