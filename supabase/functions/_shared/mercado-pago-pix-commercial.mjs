// Commercial Pix transport, server-only. Not an HTTP endpoint.
// Caller must reserve an immutable checkout payment intent transactionally,
// using a server-calculated total; no browser-provided amount/credentials.
const BASE='https://api.mercadopago.com/v1/payments';
const WEBHOOK='https://pitacco.com.br/api/integrations/webhooks/mercado-pago/production';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
const numeric=v=>typeof v==='number'&&Number.isSafeInteger(v)&&v>0?String(v):typeof v==='string'&&/^[1-9][0-9]{0,29}$/.test(v)?v:null;
const states=new Set(['pending','in_process','approved','rejected','cancelled','refunded','charged_back']);
function scope(c,a,now){
 if(c?.environment!=='production'||c?.live_mode!=='true'||c.confirmed!==true||!uuid(c.store_id)||!numeric(c.merchant_user_id)||typeof c.access_token!=='string'||!c.access_token.startsWith('APP_USR-')||c.access_token.length>4096||/\s/.test(c.access_token)||!Number.isFinite(Date.parse(c.expires_at))||Date.parse(c.expires_at)<=now)throw Error('commercial_credential_unavailable');
 if(!uuid(a?.id)||!uuid(a.checkout_id)||a.store_id!==c.store_id||a.merchant_user_id!==numeric(c.merchant_user_id)||a.authorized!==true||!Number.isSafeInteger(a.amount_cents)||a.amount_cents<=0||a.amount_cents>99999999||a.currency!=='BRL')throw Error('invalid_checkout_intent');
 return 'pitacco-mp-checkout-'+a.id;
}
async function request(url,c,options,fetcher){
 let r;
 try{r=await fetcher(url,{...options,headers:{accept:'application/json',authorization:'Bearer '+c.access_token,...options.headers},redirect:'error',signal:AbortSignal.timeout(12000)})}catch{throw Error('payment_outcome_unknown')}
 if(!r.ok)throw Error('payment_outcome_unknown');
 try{return await r.json()}catch{throw Error('payment_outcome_unknown')}
}
function verified(b,c,a,reference,now){
 const id=numeric(b?.id);
 if(!id||b.live_mode!==true||numeric(b.collector_id)!==numeric(c.merchant_user_id)||b.external_reference!==reference||b.payment_method_id!=='pix'||b.currency_id!=='BRL'||!Number.isFinite(b.transaction_amount)||Math.abs(b.transaction_amount*100-a.amount_cents)>0.00001||!states.has(b.status))throw Error('payment_scope_unconfirmed');
 const updated=Date.parse(b.date_last_updated);
 if(!Number.isFinite(updated)||updated>now+300000)throw Error('payment_timestamp_unconfirmed');
 const result={payment_id:id,status:b.status,amount_cents:a.amount_cents,external_reference:reference,provider_updated_at:new Date(updated).toISOString()};
 const expiry=Date.parse(b.date_of_expiration);
 if(b.status==='pending'&&Number.isFinite(expiry)&&expiry>now){
  result.expires_at=new Date(expiry).toISOString();
  const qr=b.point_of_interaction?.transaction_data;
  if(typeof qr?.qr_code==='string'&&qr.qr_code.length>=20&&qr.qr_code.length<=4096&&typeof qr.qr_code_base64==='string'&&qr.qr_code_base64.length<=300000&&qr.qr_code_base64.length>=12&&/^[A-Za-z0-9+/]+={0,2}$/.test(qr.qr_code_base64))Object.assign(result,{qr_code:qr.qr_code,qr_code_base64:qr.qr_code_base64});
 }
 return result;
}
export async function createCommercialPix(c,a,payer,{fetcher=fetch,now=Date.now()}={}){
 if(c?.commercial_pix_enabled!==true)throw Error('commercial_pix_disabled');
 const reference=scope(c,a,now);
 if(a.dispatch_state!=='claimed'||a.payment_id!=null)throw Error('checkout_intent_not_dispatchable');
 // Expiration is immutable and reserved in the server intent (at least 30m per provider).
 const expiry=Date.parse(a.expires_at);
 if(!Number.isFinite(expiry)||expiry-now<1800000||expiry-now>3600000)throw Error('invalid_checkout_expiry');
 if(typeof payer?.email!=='string'||payer.email.length>254||!/^\S+@\S+\.\S+$/.test(payer.email)||!['CPF','CNPJ'].includes(payer.identification_type)||typeof payer.identification_number!=='string'||!(payer.identification_type==='CPF'?/^\d{11}$/:/^\d{14}$/).test(payer.identification_number))throw Error('invalid_payer');
 const b=await request(BASE,c,{method:'POST',headers:{'content-type':'application/json','X-Idempotency-Key':a.id},body:JSON.stringify({transaction_amount:a.amount_cents/100,payment_method_id:'pix',description:'Pedido Pitacco',external_reference:reference,notification_url:WEBHOOK,date_of_expiration:new Date(expiry).toISOString(),payer:{email:payer.email,identification:{type:payer.identification_type,number:payer.identification_number}}})},fetcher);
 return verified(b,c,a,reference,now);
}
async function verifiedPayment(c,a,fetcher,now){
 const reference=scope(c,a,now);
 const id=numeric(a.payment_id);
 if(!id)throw Error('payment_scope_unconfirmed');
 const b=await request(BASE+'/'+id,c,{method:'GET'},fetcher);
 const result=verified(b,c,a,reference,now);
 if(result.payment_id!==id)throw Error('payment_scope_unconfirmed');
 return {result,body:b};
}
export async function readCommercialPix(c,a,{fetcher=fetch,now=Date.now()}={}){
 return (await verifiedPayment(c,a,fetcher,now)).result;
}

const refundHeaders={'X-Render-In-Process-Refunds':'true'};
const toCents=value=>typeof value==='number'&&Number.isFinite(value)&&value>=0&&
 Math.abs(value*100-Math.round(value*100))<0.00001?Math.round(value*100):null;

export async function readCommercialPixRefund(c,a,{fetcher=fetch,now=Date.now()}={}){
 const {result,body}=await verifiedPayment(c,a,fetcher,now);
 const refunded=toCents(body.transaction_amount_refunded);
 if(refunded===null||refunded>a.amount_cents)throw Error('payment_scope_unconfirmed');
 if(result.status==='refunded'){
  if(refunded!==a.amount_cents)throw Error('payment_scope_unconfirmed');
  return {state:'refunded',updatedAt:result.provider_updated_at};
 }
 if(result.status!=='approved')return {state:'not_refundable'};
 const prior=await request(BASE+'/'+result.payment_id+'/refunds',c,{method:'GET',headers:refundHeaders},fetcher);
 if(!Array.isArray(prior)||prior.some(r=>numeric(r?.payment_id)!==result.payment_id||
  !numeric(r.id)||!['approved','in_process','rejected','cancelled'].includes(r.status)||
  !(toCents(r.amount)>0)))throw Error('payment_scope_unconfirmed');
 if(prior.some(r=>r.status==='in_process'))return {state:'processing'};
 const approved=prior.filter(r=>r.status==='approved').reduce((sum,r)=>sum+toCents(r.amount),0);
 if(approved>a.amount_cents)throw Error('payment_scope_unconfirmed');
 if(refunded===a.amount_cents||approved===a.amount_cents)return {state:'processing'};
 if(refunded>0||body.status_detail==='partially_refunded'||approved>0){
  return {state:'prior_refund'};
 }
 // Only a pristine approved payment may be submitted, even if a prior
 // external attempt is listed as rejected or cancelled.
 return {state:prior.length?'not_refundable':'eligible'};
}

export async function submitCommercialPixFullRefund(c,a,id,{fetcher=fetch,now=Date.now()}={}){
 scope(c,a,now);
 const paymentId=numeric(a.payment_id);
 if(!paymentId||!uuid(id))throw Error('payment_scope_unconfirmed');
 let response;
 try{
  response=await fetcher(BASE+'/'+paymentId+'/refunds',{
   method:'POST',redirect:'error',signal:AbortSignal.timeout(12000),
   headers:{...refundHeaders,accept:'application/json',authorization:'Bearer '+c.access_token,
    'content-type':'application/json','X-Idempotency-Key':id},
   // Mercado Pago selects the full refund operation when amount is omitted.
   body:'{}'
  });
 }catch{return 'outcome_unknown'}
 if(!response.ok){
  if([401,403].includes(response.status))return 'provider_rejected';
  // A bare 400 can also indicate Pix contingency. Classify only documented
  // explicit refusals and otherwise reconcile as an unknown outcome.
  let error;
  try{error=await response.json()}catch{return 'outcome_unknown'}
  const code=String(error?.cause?.[0]?.code??error?.error??'');
  if(['insufficient_balance','not_enough_money'].includes(code))return 'insufficient_balance';
  if(['2024','2063','15016'].includes(code))return 'provider_rejected';
  return 'outcome_unknown';
 }
 try{
  const refund=await response.json();
  if(numeric(refund.payment_id)!==paymentId||!numeric(refund.id)||toCents(refund.amount)!==a.amount_cents){
   return 'payment_mismatch';
  }
  return ['approved','in_process'].includes(refund.status)?'provider_processing':'outcome_unknown';
 }catch{return 'outcome_unknown'}
}
export async function recoverCommercialPix(c,a,{fetcher=fetch,now=Date.now()}={}){
 scope(c,a,now);
 if(!['claimed','unknown'].includes(a.dispatch_state)||a.payment_id!=null)throw Error('checkout_intent_not_recoverable');
 const url=new URL(BASE+'/search');
 url.searchParams.set('external_reference','pitacco-mp-checkout-'+a.id);
 url.searchParams.set('limit','2');
 url.searchParams.set('range','date_created');url.searchParams.set('begin_date','NOW-1DAYS');url.searchParams.set('end_date','NOW');
 const b=await request(url.href,c,{method:'GET'},fetcher);
 if(Array.isArray(b?.results)&&b.results.length===0&&b.paging?.total===0)throw Error('payment_not_found');
 if(!Array.isArray(b?.results)||b.results.length!==1||b.paging?.total!==1||!numeric(b.results[0]?.id))throw Error('payment_outcome_unknown');
 return readCommercialPix(c,{...a,payment_id:numeric(b.results[0].id)},{fetcher,now});
}
