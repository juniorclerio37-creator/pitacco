import {openCredentials} from './integration-credential-crypto.mjs';
import {readCommercialPixRefund,submitCommercialPixFullRefund} from './mercado-pago-pix-commercial.mjs';

export async function runCommercialRefund({rpc,keyId,masterKey,fetcher=fetch,now=Date.now}){
 const job=await rpc('pitacco_mp_commercial_refund_claim',{});
 if(job===null)return 'idle';
 const lease={p_id:job.id,p_lease:job.lease};
 const finish=async (state,reason,updatedAt=null)=>{
  if(await rpc('pitacco_mp_commercial_refund_finish',{
   ...lease,p_state:state,p_reason:reason,p_provider_updated_at:updatedAt
  })!==true)throw Error('refund_result_unconfirmed');
  return 'recorded';
 };
 if(job.issue)return finish('review_required',job.issue);

 const payment=job.attempt;
 let credentials;
 try{
  const envelope=job.credential;
  if(envelope?.key_id!==keyId)throw Error('credential_unavailable');
  const fields=await openCredentials(envelope,{
   provider:'mercado-pago',environment:'production',storeId:payment.store_id,revision:envelope.revision
  },async()=>masterKey);
  if(fields.merchant_user_id!==payment.merchant_user_id||fields.live_mode!=='true'||
   fields.expires_at!==new Date(job.expires_at).toISOString())throw Error('credential_mismatch');
  credentials={...fields,store_id:payment.store_id,environment:'production',confirmed:true};
 }catch{return finish('review_required','credential_unavailable')}

 const read=()=>readCommercialPixRefund(credentials,payment,{fetcher,now:now()});
 let status;
 try{status=await read()}
 catch(e){
  if(e.message==='payment_outcome_unknown')return finish(job.state,'outcome_unknown');
  return finish('review_required','payment_mismatch');
 }

 if(status.state==='refunded')return finish('refunded','confirmed',status.updatedAt);
 if(status.state==='prior_refund')return finish('review_required','prior_partial_refund');
 if(status.state==='not_refundable')return finish('review_required','payment_not_refundable');
 if(status.state==='processing')return finish(job.state,'provider_processing');
 if(job.state==='processing')return finish('processing','outcome_unknown');
 if(!job.may_submit)return finish('review_required','payment_not_refundable');

 // If the permit RPC times out, abandon this tick. A subsequent worker only
 // reads when the permit committed, even if this process never sent the POST.
 if(await rpc('pitacco_mp_commercial_refund_begin',{
  ...lease,p_revision:job.credential.revision
 })!==true)return finish('review_required','authorization_expired');

 const result=await submitCommercialPixFullRefund(credentials,payment,job.id,{fetcher,now:now()});
 try{status=await read()}
 catch(e){
  if(e.message!=='payment_outcome_unknown')return finish('review_required','payment_mismatch');
  return finish('processing',result);
 }
 if(status.state==='refunded')return finish('refunded','confirmed',status.updatedAt);
 if(status.state==='processing')return finish('processing','provider_processing');
 if(status.state==='prior_refund')return finish('review_required','prior_partial_refund');
 if(status.state==='not_refundable')return finish('review_required','payment_not_refundable');
 if(['insufficient_balance','provider_rejected','payment_mismatch'].includes(result)){
  return finish('review_required',result);
 }
 return finish('processing',result);
}
