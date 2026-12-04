// Trusted sandbox runner. Only the persisted reservation chooses account, quote,
// price and provider. The synthetic payload must match the preapproved hash in
// the send-permit RPC. No production fallback or automatic send retry.
import {openCredentials} from './integration-credential-crypto.mjs';
import {lalamoveAccountFingerprint} from './integration-lalamove-merchant.mjs';
import {dispatchMerchantLalamoveSandboxWithLedger} from './integration-lalamove-merchant-dispatch.mjs';
import {createUberMerchantTokenManager,uberPostgresTokenCache,uberClientFingerprint} from './integration-uber-merchant-token.mjs';
import {dispatchMerchantUberSandbox} from './integration-uber-merchant-dispatch.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
export function createSandboxDispatchRunner({rpc,keyId,masterKey,fetcher=fetch,now=Date.now}){
 if(typeof rpc!=='function'||!(masterKey instanceof Uint8Array)||masterKey.length!==32||typeof keyId!=='string'||!keyId)throw Error('invalid_runner');
 const resolveKey=async id=>{if(id!==keyId)throw Error('unknown_key');return masterKey};
 return async function run({reservationId,fixture}={}){
  if(!uuid(reservationId)||!fixture||Object.keys(fixture).some(k=>!['sender','recipient','pickupAddress','dropoffAddress'].includes(k)))throw Error('invalid_fixture');
  const c=await rpc('pitacco_delivery_hub_sandbox_dispatch_context',{p_reservation:reservationId}),a=c?.account;
  if(c?.reservationId!==reservationId||c.environment!=='sandbox'||!['lalamove','uber-direct'].includes(c.provider)||!uuid(c.storeId)||!uuid(c.orderId)||!uuid(a?.receiver_id)||a.store_id!==c.storeId||a.environment!=='sandbox'||a.revision!==c.credentialRevision||!Number.isSafeInteger(c.credentialRevision)||c.credentialRevision<1||!['bike','moto'].includes(c.vehicle))throw Error('reservation_unavailable');
  const scope={provider:c.provider,storeId:c.storeId,environment:'sandbox',revision:c.credentialRevision};
  const base={...c,environmentVerified:true,syntheticFixtureVerified:true,bindingVerified:true,sender:fixture.sender,recipient:fixture.recipient};
  // Only load current credentials through the receiver's scope, never a browser.
  async function load(){
   const current=await rpc(c.provider==='lalamove'?'pitacco_lalamove_merchant_receiver_context':'pitacco_uber_merchant_receiver_context',{p_receiver:a.receiver_id,p_environment:'sandbox'});
   if(current?.receiver_id!==a.receiver_id||current.store_id!==scope.storeId||current.environment!=='sandbox'||current.revision!==scope.revision||current.account_fingerprint!==a.account_fingerprint||current.customer_id!==a.customer_id||current.client_fingerprint!==a.client_fingerprint)throw Error('credential_changed');
   return openCredentials(current.envelope,scope,resolveKey);
  }
  if(c.provider==='lalamove'){
   const fields=await load();
   try{
    if(a.account_fingerprint!==c.accountReference||await lalamoveAccountFingerprint(fields.api_key,'sandbox')!==c.accountReference)throw Error('account_mismatch');
    return await dispatchMerchantLalamoveSandboxWithLedger({...base,fields,accountFingerprint:c.accountReference},{rpc,fetcher,now});
   }finally{for(const k of Object.keys(fields))fields[k]=''}
  }
  if(!uuid(a.customer_id)||a.customer_id!==c.accountReference)throw Error('account_mismatch');
  // This is a synthetic, explicitly preapproved quote, not proof that Uber
  // supports selecting a vehicle in production. Real modal availability stays gated.
  const tokenManager=createUberMerchantTokenManager({loadCurrent:async()=>{
   const fields=await load();
   if(fields.customer_id!==a.customer_id||await uberClientFingerprint(fields.client_id)!==a.client_fingerprint)throw Error('account_mismatch');
   return {...scope,authorized:true,fields};
  },cache:uberPostgresTokenCache(rpc),keyId,masterKey,fetcher,now});
  return dispatchMerchantUberSandbox({...base,customerId:a.customer_id,vehicleVerified:true,pickupAddress:fixture.pickupAddress,dropoffAddress:fixture.dropoffAddress},{rpc,tokenManager,fetcher,now});
 };
}
