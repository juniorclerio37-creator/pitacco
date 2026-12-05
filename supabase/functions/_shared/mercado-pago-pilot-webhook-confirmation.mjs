import {openCredentials} from './integration-credential-crypto.mjs';
import {readProductionPilotPix} from './mercado-pago-pix-production-pilot.mjs';

// Only already-bound pilot payments with a persisted signed receipt can be processed.
// No payment creation, order update, merchant session or browser supplied credentials.
export async function reconcilePilotWebhook(paymentId,{rpc,keyId,masterKey,fetcher=fetch,now=Date.now}){
 if(typeof paymentId!=='string'||!/^[1-9][0-9]{0,29}$/.test(paymentId))throw Error('invalid_payment_id');
 const scope=await rpc('pitacco_mp_pilot_webhook_scope',{p_payment_id:paymentId});
 if(scope===null)return {processed:false};
 const a=scope?.attempt,e=scope?.credential;
 if(!a||a.payment_id!==paymentId||a.dispatch_state!=='recorded'||typeof scope.receipt_id!=='string'||e?.key_id!==keyId||!Number.isSafeInteger(e.revision)||e.revision<1)throw Error('invalid_webhook_scope');
 const fields=await openCredentials(e,{provider:'mercado-pago',environment:'production',storeId:a.store_id,revision:e.revision},async()=>masterKey);
 if(fields.merchant_user_id!==a.merchant_user_id||fields.live_mode!=='true'||fields.expires_at!==new Date(scope.expires_at).toISOString())throw Error('credential_mismatch');
 const result=await readProductionPilotPix({...fields,store_id:a.store_id,environment:'production',confirmed:true},a,paymentId,{fetcher,now:now()});
 if(!result.provider_updated_at)throw Error('missing_provider_timestamp');
 const saved=await rpc('pitacco_mp_pilot_webhook_apply',{p_receipt:scope.receipt_id,p_attempt:a.id,p_payment_id:paymentId,p_store:a.store_id,p_merchant_user_id:a.merchant_user_id,p_amount_cents:a.amount_cents,p_status:result.status,p_provider_updated_at:result.provider_updated_at});
 if(saved?.processed!==true)throw Error('webhook_reconciliation_unconfirmed');
 return saved;
}
