// Server-only bridge between a checkout capability and payment dispatch.
// The future HTTP entry point must validate request size, rate limits and origin.
import {dispatchCommercialPix} from './mercado-pago-commercial-dispatch.mjs';
import {reconcileCommercialWebhook} from './mercado-pago-commercial-webhook.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const payerValid=p=>typeof p?.email==='string'&&p.email.length<=254&&/^\S+@\S+\.\S+$/.test(p.email)&&typeof p.identification_number==='string'&&(p.identification_type==='CPF'?/^\d{11}$/.test(p.identification_number):p.identification_type==='CNPJ'&&/^\d{14}$/.test(p.identification_number));
const prepareFields=['p_customer','p_phone','p_address','p_items','p_fulfillment','p_notes','p_expected_cents','p_quote','p_scheduled_for','p_key','p_coupon','p_reward','p_price_revision','p_use_loyalty'];
export async function commercialCheckout(input,deps){
 const {rpc,enabled=false,dispatch=dispatchCommercialPix,reconcile=reconcileCommercialWebhook}=deps;
 const {slug,checkoutId,capability,action,checkout,payer}=input||{};
 if(typeof rpc!=='function'||typeof slug!=='string'||!/^[a-z0-9][a-z0-9-]{2,59}$/.test(slug)||!uuid(checkoutId)||typeof capability!=='string'||!/^[0-9a-f]{64}$/.test(capability)||!['create','status','recover'].includes(action))throw Error('invalid_checkout');
 const bound={p_slug:slug,p_request:checkoutId,p_capability:capability};
 const status=async()=>{
  const s=await rpc('pitacco_mp_commercial_client_status',bound);
  if(!uuid(s?.store_id)||!uuid(s.intent_id)||s.checkout_id!==checkoutId||!Number.isSafeInteger(s.amount_cents)||s.amount_cents<=0)throw Error('checkout_status_unconfirmed');
  return s;
 };
 if(action==='create'){
  if(enabled!==true)throw Error('commercial_pix_disabled');
  if(!payerValid(payer)||!checkout||!Array.isArray(checkout.p_items)||!Number.isSafeInteger(checkout.p_expected_cents)||checkout.p_expected_cents<=0)throw Error('invalid_checkout');
  const args={...bound};
  for(const k of prepareFields)if(Object.hasOwn(checkout,k))args[k]=checkout[k];
  const prepared=await rpc('pitacco_mp_commercial_prepare_bound',args);
  if(!uuid(prepared?.intent_id)||!uuid(prepared.store_id)||prepared.checkout_id!==checkoutId)throw Error('checkout_preparation_unconfirmed');
 }
 let s=await status(), result=null;
 if(action==='recover'&&s.dispatch_state==='reserved'&&s.restart_allowed!==true&&Date.parse(s.expires_at)<=(deps.now||Date.now)()+1800000){
  await rpc('pitacco_mp_commercial_close_expired_reservation',bound);
  s=await status();
 }
 if((action==='create'&&s.dispatch_state==='reserved')||(action==='recover'&&['claimed','unknown','recorded'].includes(s.dispatch_state)&&s.finalization_state==='waiting')){
  try{
   result=await dispatch({storeId:s.store_id,checkoutId,intentId:s.intent_id,payer,action:action==='create'?'create':'recover'},deps);
  }catch{
   // The reserved intent may have been claimed by another request. No POST retry.
   s=await status();
   return {...safeStatus(s),recovery_required:s.finalization_state==='waiting'&&['claimed','unknown','recorded'].includes(s.dispatch_state)};
  }
  if(result?.payment_id){
   try{await reconcile(result.payment_id,deps)}catch{/* receipt may not have arrived yet */}
  }
  s=await status();
 }
 const safe=safeStatus(s);
 if(s.payment_status==='pending'&&s.finalization_state==='waiting'&&result?.status==='pending'&&result.amount_cents===s.amount_cents&&result.qr_code&&result.qr_code_base64&&Date.parse(result.expires_at)>(deps.now||Date.now)())Object.assign(safe,{qr_code:result.qr_code,qr_code_base64:result.qr_code_base64,qr_expires_at:result.expires_at});
 return safe;
}
function safeStatus(s){
 return {checkout_id:s.checkout_id,amount_cents:s.amount_cents,expires_at:s.expires_at,dispatch_state:s.dispatch_state,payment_status:s.payment_status,finalization_state:s.finalization_state,restart_allowed:s.restart_allowed===true,...(s.finalization_state==='completed'&&s.order?{order:s.order}:{})};
}
