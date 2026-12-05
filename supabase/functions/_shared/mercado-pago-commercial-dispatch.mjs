// Internal orchestrator: callers must authenticate checkout ownership before invoking.
import {openCredentials} from './integration-credential-crypto.mjs';
import {createCommercialPix,readCommercialPix,recoverCommercialPix} from './mercado-pago-pix-commercial.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
export async function dispatchCommercialPix({storeId,checkoutId,intentId,payer,action},{rpc,keyId,masterKey,fetcher=fetch,now=Date.now}){
 if(!uuid(storeId)||!uuid(checkoutId)||!uuid(intentId)||!['create','recover'].includes(action)||typeof rpc!=='function'||typeof keyId!=='string'||!keyId||!(masterKey instanceof Uint8Array)||masterKey.length!==32)throw Error('invalid_dispatch_request');
 if(action==='create'&&(!payer||typeof payer.email!=='string'||payer.email.length>254||!/^\S+@\S+\.\S+$/.test(payer.email)||typeof payer.identification_number!=='string'||!(payer.identification_type==='CPF'?/^\d{11}$/.test(payer.identification_number):payer.identification_type==='CNPJ'&&/^\d{14}$/.test(payer.identification_number))))throw Error('invalid_payer');
 const ids={p_store:storeId,p_checkout:checkoutId,p_intent:intentId};
 const data=await rpc('pitacco_mp_commercial_dispatch_scope',{...ids,p_claim:action==='create'});
 if(!data)throw Error('checkout_intent_not_dispatchable');
 const a=data.attempt,e=data.credential;
 if(a?.id!==intentId||a.store_id!==storeId||a.checkout_id!==checkoutId||a.authorized!==true||e?.key_id!==keyId||!Number.isSafeInteger(e.revision)||e.revision<1)throw Error('invalid_dispatch_scope');
 const fields=await openCredentials(e,{provider:'mercado-pago',environment:'production',storeId,revision:e.revision},async()=>masterKey);
 if(fields.merchant_user_id!==a.merchant_user_id||fields.live_mode!=='true'||fields.expires_at!==new Date(data.expires_at).toISOString())throw Error('credential_mismatch');
 const context={...fields,environment:'production',store_id:storeId,confirmed:true,commercial_pix_enabled:action==='create'};
 // A failed POST or failed persistence leaves the durable claim intact.
 // Recovery reads by ID/reference and never submits a second POST.
 const opts={fetcher,now:now()};
 const result=action==='create'?await createCommercialPix(context,a,payer,opts):a.payment_id?await readCommercialPix(context,a,opts):await recoverCommercialPix(context,a,opts);
 const saved=await rpc('pitacco_mp_commercial_dispatch_record',{...ids,p_merchant:a.merchant_user_id,p_amount:a.amount_cents,p_payment:result.payment_id,p_status:result.status,p_updated:result.provider_updated_at});
 if(saved?.payment_id!==result.payment_id||saved.payment_status!==result.status)throw Error('payment_record_unconfirmed');
 // Provider approval alone is not proof that the order was finalized.
 return {...result,intent_id:intentId,checkout_id:checkoutId};
}
