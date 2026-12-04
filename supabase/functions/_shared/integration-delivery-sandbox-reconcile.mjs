import {openCredentials} from './integration-credential-crypto.mjs';
import {lalamoveAccountFingerprint} from './integration-lalamove-merchant.mjs';
import {uberClientFingerprint,createUberMerchantTokenManager,uberPostgresTokenCache} from './integration-uber-merchant-token.mjs';
import {readLalamoveTestCard,readUberDirectTestCard} from './integration-partner-card-readers.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
export function createSandboxReconciler({rpc,keyId,masterKey,fetcher=fetch,now=Date.now}){
 if(typeof rpc!=='function'||!(masterKey instanceof Uint8Array)||masterKey.length!==32||!keyId)throw Error('invalid_worker_config');
 const resolveKey=async k=>{if(k!==keyId)throw Error('unknown_key');return masterKey};
 return async function reconcileOne(){
  const c=await rpc('pitacco_delivery_hub_sandbox_reconcile_claim',{});
  if(c===null)return {state:'idle'};
  const a=c?.account;
  if(!uuid(c?.dispatch_id)||!uuid(c?.lease_id)||!uuid(c?.event_id)||!uuid(c?.order_id)||!['lalamove','uber-direct'].includes(c.provider)||a?.environment!=='sandbox'||!uuid(a.store_id)||!uuid(a.receiver_id)||!Number.isSafeInteger(a.revision)||a.revision<1||!['bike','moto'].includes(c.vehicle)||typeof c.provider_reference!=='string'||!/^[A-Za-z0-9_-]{1,160}$/.test(c.provider_reference))throw Error('invalid_claim');
  const scope={provider:c.provider,storeId:a.store_id,environment:'sandbox',revision:a.revision};
  let card=null,fields;
  try{
   const base={environment:'sandbox',environmentVerified:true,testFixture:true,bindingVerified:true,providerOrderId:c.provider_reference};
   // Always obtain current credentials; the event is only a wake-up signal.
   const load=async()=>{
    const current=await rpc(c.provider==='lalamove'?'pitacco_lalamove_merchant_receiver_context':'pitacco_uber_merchant_receiver_context',{p_receiver:a.receiver_id,p_environment:'sandbox'});
    if(current?.store_id!==a.store_id||current.environment!=='sandbox'||current.receiver_id!==a.receiver_id||current.revision!==a.revision||current.account_fingerprint!==a.account_fingerprint||current.customer_id!==a.customer_id||current.client_fingerprint!==a.client_fingerprint)throw Error('scope_changed');
    return openCredentials(current.envelope,scope,resolveKey);
   };
   fields=await load();
   if(c.provider==='lalamove'){
    if(await lalamoveAccountFingerprint(fields.api_key,'sandbox')!==a.account_fingerprint)throw Error('scope_changed');
    card=await readLalamoveTestCard({...base,apiKey:fields.api_key,apiSecret:fields.api_secret,vehicle:c.vehicle,vehicleVerified:true},{fetcher,now});
   }else{
    if(!uuid(a.customer_id)||fields.customer_id!==a.customer_id||await uberClientFingerprint(fields.client_id)!==a.client_fingerprint)throw Error('scope_changed');
    const manager=createUberMerchantTokenManager({loadCurrent:async()=>{const f=await load();if(f.customer_id!==a.customer_id||await uberClientFingerprint(f.client_id)!==a.client_fingerprint)throw Error('scope_changed');return {...scope,authorized:true,fields:f}},cache:uberPostgresTokenCache(rpc),keyId,masterKey,fetcher,now});
    const token=await manager.get();
    try{card=await readUberDirectTestCard({...base,customerId:a.customer_id,accessToken:token.accessToken},{fetcher})}catch(e){if(e.message==='authentication_rejected')await manager.invalidate(token).catch(()=>false);throw e}
   }
   if(card?.provider!==c.provider||card.verified!==true||!['searching','courier_on_way','courier_arrived','reassigning','checking','in_delivery','delivered','attention'].includes(card.state))throw Error('invalid_snapshot');
  }catch{card=null}
  finally{if(fields)for(const k of Object.keys(fields))fields[k]=''}
  const result=await rpc('pitacco_delivery_hub_sandbox_reconcile_finish_v3',{p_dispatch:c.dispatch_id,p_lease:c.lease_id,p_state:card?.state??null,p_vehicle:card?.vehicle??null,p_cancel_observed:card?.state==='attention'&&card.cancellationObserved===true,p_occurrence:card?.state==='attention'?card.occurrence??null:null});
  if(result?.committed!==true)return {state:'lease_lost'};
  return {state:result.reconciled===true?'reconciled':'deferred'};
 };
}
