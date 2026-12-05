// Server-only adapter. Not an HTTP endpoint. Caller must obtain the sandbox
// merchant credential from the scope-bound encrypted vault and persist a unique
// immutable test attempt before calling. Never pass browser-provided credentials.
const base='https://api.mercadopago.com/v1/payments';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
const numeric=v=>typeof v==='number'&&Number.isSafeInteger(v)&&v>0?String(v):typeof v==='string'&&/^[1-9][0-9]{0,29}$/.test(v)?v:null;
function validate(context,attempt,now){
 if(context?.environment!=='sandbox'||context?.live_mode!=='false'||!uuid(context.store_id)||!numeric(context.merchant_user_id)||typeof context.access_token!=='string'||!context.access_token||context.access_token.length>4096||/\s/.test(context.access_token)||!Number.isFinite(Date.parse(context.expires_at))||Date.parse(context.expires_at)<=now)throw Error('sandbox_credential_required');
 if(!uuid(attempt?.id)||attempt.store_id!==context.store_id||!Number.isSafeInteger(attempt.amount_cents)||attempt.amount_cents<100||attempt.amount_cents>1000)throw Error('invalid_test_attempt');
 return 'pitacco-mp-test-'+attempt.id;
}
async function request(url,context,options,fetcher){
 let response;
 try{response=await fetcher(url,{...options,headers:{accept:'application/json',authorization:'Bearer '+context.access_token,...options.headers},redirect:'error',signal:AbortSignal.timeout(12000)})}catch{throw Error('payment_outcome_unknown')}
 if(!response.ok)throw Error('payment_not_confirmed');
 try{return await response.json()}catch{throw Error('payment_outcome_unknown')}
}
function verify(body,context,attempt,reference){
 if(body?.live_mode!==false||!numeric(body.id)||numeric(body.collector_id)!==numeric(context.merchant_user_id)||body.external_reference!==reference||body.payment_method_id!=='pix'||body.currency_id!=='BRL'||typeof body.transaction_amount!=='number'||Math.abs(body.transaction_amount*100-attempt.amount_cents)>0.00001||!['pending','in_process','approved','rejected','cancelled','refunded','charged_back'].includes(body.status))throw Error('payment_scope_unconfirmed');
 return {payment_id:numeric(body.id),status:body.status,amount_cents:attempt.amount_cents,environment:'sandbox',external_reference:reference};
}
export async function createSandboxPix(context,attempt,payer,{fetcher=fetch,now=Date.now()}={}){
 const reference=validate(context,attempt,now);
 // Test buyer only. The eventual endpoint must authorize an explicit test buyer,
 // bind all inputs to the immutable attempt, and never expose this call to checkout.
 if(typeof payer?.email!=='string'||payer.email.length>254||!/^\S+@\S+\.\S+$/.test(payer.email)||!['CPF','CNPJ'].includes(payer.identification_type)||typeof payer.identification_number!=='string'||!/^\d{11}$|^\d{14}$/.test(payer.identification_number)||(payer.identification_type==='CPF'?payer.identification_number.length!==11:payer.identification_number.length!==14))throw Error('invalid_test_buyer');
 const body=await request(base,context,{method:'POST',headers:{'content-type':'application/json','X-Idempotency-Key':attempt.id},body:JSON.stringify({transaction_amount:attempt.amount_cents/100,payment_method_id:'pix',description:'Pitacco - teste de homologação',external_reference:reference,payer:{email:payer.email,identification:{type:payer.identification_type,number:payer.identification_number}}})},fetcher);
 const result=verify(body,context,attempt,reference),qr=body.point_of_interaction?.transaction_data;
 if(result.status!=='pending'||typeof qr?.qr_code!=='string'||qr.qr_code.length<20||qr.qr_code.length>4096||typeof qr.qr_code_base64!=='string'||qr.qr_code_base64.length>300000||!/^[A-Za-z0-9+/]+={0,2}$/.test(qr.qr_code_base64))throw Error('pix_qr_unconfirmed');
 return {...result,qr_code:qr.qr_code,qr_code_base64:qr.qr_code_base64};
}
export async function readSandboxPix(context,attempt,paymentId,{fetcher=fetch,now=Date.now()}={}){
 const reference=validate(context,attempt,now);
 if(!numeric(paymentId)||numeric(attempt.payment_id)!==numeric(paymentId))throw Error('payment_scope_unconfirmed');
 const body=await request(base+'/'+numeric(paymentId),context,{method:'GET'},fetcher);
 const result=verify(body,context,attempt,reference);
 if(result.payment_id!==numeric(paymentId))throw Error('payment_scope_unconfirmed');
 return result;
}
