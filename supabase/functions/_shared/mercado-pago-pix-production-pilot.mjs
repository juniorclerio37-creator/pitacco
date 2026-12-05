// Server-only controlled production pilot. No HTTP endpoint. Caller must load an
// immutable individually authorized attempt and the confirmed merchant token from the vault.
// Never use browser-provided credentials or attempt authorization.
const base='https://api.mercadopago.com/v1/payments';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
const numeric=v=>typeof v==='number'&&Number.isSafeInteger(v)&&v>0?String(v):typeof v==='string'&&/^[1-9][0-9]{0,29}$/.test(v)?v:null;
function validate(context,attempt,now){
 if(context?.environment!=='production'||context?.live_mode!=='true'||context.confirmed!==true||!uuid(context.store_id)||!numeric(context.merchant_user_id)||typeof context.access_token!=='string'||!context.access_token.startsWith('APP_USR-')||context.access_token.length>4096||/\s/.test(context.access_token)||!Number.isFinite(Date.parse(context.expires_at))||Date.parse(context.expires_at)<=now)throw Error('confirmed_production_credential_required');
 if(!uuid(attempt?.id)||attempt.store_id!==context.store_id||!Number.isSafeInteger(attempt.amount_cents)||attempt.amount_cents!==100||attempt.authorized!==true||attempt.merchant_user_id!==numeric(context.merchant_user_id))throw Error('invalid_authorized_pilot_attempt');
 return 'pitacco-mp-pilot-'+attempt.id;
}
async function request(url,context,options,fetcher){
 let response;
 try{response=await fetcher(url,{...options,headers:{accept:'application/json',authorization:'Bearer '+context.access_token,...options.headers},redirect:'error',signal:AbortSignal.timeout(12000)})}catch{throw Error('payment_outcome_unknown')}
 if(!response.ok){
  let code='';try{const d=await response.json();const raw=String(d?.cause?.[0]?.code??'');if(/^\d{1,6}$/.test(raw))code='_'+raw;}catch{}
  throw Error('provider_http_'+response.status+code);
 }
 try{return await response.json()}catch{throw Error('payment_outcome_unknown')}
}
function verify(body,context,attempt,reference){
 if(body?.live_mode!==true||!numeric(body.id)||numeric(body.collector_id)!==numeric(context.merchant_user_id)||body.external_reference!==reference||body.payment_method_id!=='pix'||body.currency_id!=='BRL'||typeof body.transaction_amount!=='number'||Math.abs(body.transaction_amount*100-attempt.amount_cents)>0.00001||!['pending','in_process','approved','rejected','cancelled','refunded','charged_back'].includes(body.status))throw Error('payment_scope_unconfirmed');
 return {payment_id:numeric(body.id),status:body.status,amount_cents:attempt.amount_cents,environment:'production',external_reference:reference};
}
export async function createProductionPilotPix(context,attempt,payer,{fetcher=fetch,now=Date.now()}={}){
 const reference=validate(context,attempt,now);
 if(attempt.dispatch_state!=='claimed'||attempt.payment_id!=null)throw Error('attempt_not_dispatchable');
 // Real buyer only. An authenticated pilot endpoint must bind the supplied payer
 // to the immutable authorized attempt. Never invoke from public checkout.
 if(typeof payer?.email!=='string'||payer.email.length>254||!/^\S+@\S+\.\S+$/.test(payer.email)||!['CPF','CNPJ'].includes(payer.identification_type)||typeof payer.identification_number!=='string'||!/^\d{11}$|^\d{14}$/.test(payer.identification_number)||(payer.identification_type==='CPF'?payer.identification_number.length!==11:payer.identification_number.length!==14))throw Error('invalid_pilot_buyer');
 const body=await request(base,context,{method:'POST',headers:{'content-type':'application/json','X-Idempotency-Key':attempt.id},body:JSON.stringify({transaction_amount:attempt.amount_cents/100,payment_method_id:'pix',description:'Pitacco - piloto de homologação',external_reference:reference,notification_url:'https://pitacco.com.br/api/integrations/webhooks/mercado-pago/production',payer:{email:payer.email,identification:{type:payer.identification_type,number:payer.identification_number}}})},fetcher);
 const result=verify(body,context,attempt,reference),qr=body.point_of_interaction?.transaction_data;
 if(result.status==='pending'&&typeof qr?.qr_code==='string'&&qr.qr_code.length>=20&&qr.qr_code.length<=4096&&typeof qr.qr_code_base64==='string'&&qr.qr_code_base64.length<=300000&&/^[A-Za-z0-9+/]+={0,2}$/.test(qr.qr_code_base64))return {...result,qr_code:qr.qr_code,qr_code_base64:qr.qr_code_base64};
 return result;
}
export async function readProductionPilotPix(context,attempt,paymentId,{fetcher=fetch,now=Date.now()}={}){
 const reference=validate(context,attempt,now);
 if(!numeric(paymentId)||numeric(attempt.payment_id)!==numeric(paymentId))throw Error('payment_scope_unconfirmed');
 const body=await request(base+'/'+numeric(paymentId),context,{method:'GET'},fetcher);
 const result=verify(body,context,attempt,reference);
 if(typeof body.date_last_updated==='string'&&Number.isFinite(Date.parse(body.date_last_updated)))result.provider_updated_at=new Date(body.date_last_updated).toISOString();
 if(result.payment_id!==numeric(paymentId))throw Error('payment_scope_unconfirmed');
 const qr=body.point_of_interaction?.transaction_data;
 if(result.status==='pending'&&typeof qr?.qr_code==='string'&&qr.qr_code.length>=20&&qr.qr_code.length<=4096&&typeof qr.qr_code_base64==='string'&&qr.qr_code_base64.length<=300000&&/^[A-Za-z0-9+/]+={0,2}$/.test(qr.qr_code_base64))return {...result,qr_code:qr.qr_code,qr_code_base64:qr.qr_code_base64};
 return result;
}

export async function recoverProductionPilotPix(context,attempt,{fetcher=fetch,now=Date.now()}={}){
 const reference=validate(context,attempt,now);
 if(!['claimed','unknown'].includes(attempt.dispatch_state)||attempt.payment_id!=null)throw Error('attempt_not_recoverable');
 const url=new URL(base+'/search');url.searchParams.set('external_reference',reference);url.searchParams.set('limit','2');url.searchParams.set('sort','date_created');url.searchParams.set('criteria','desc');url.searchParams.set('range','date_created');url.searchParams.set('begin_date','NOW-1DAYS');url.searchParams.set('end_date','NOW');
 const body=await request(url.href,context,{method:'GET'},fetcher);
 if(Array.isArray(body?.results)&&body.results.length===0&&body.paging?.total===0)throw Error('payment_not_found');
 if(!Array.isArray(body?.results)||!Number.isSafeInteger(body?.paging?.total)||body.paging.total!==body.results.length||body.results.length!==1)throw Error('payment_outcome_unknown');
 const id=numeric(body.results[0]?.id);
 if(!id)throw Error('payment_scope_unconfirmed');
 // Search is discovery only; verify the full payment record through the exact ID.
 return readProductionPilotPix(context,{...attempt,payment_id:id},id,{fetcher,now});
}
