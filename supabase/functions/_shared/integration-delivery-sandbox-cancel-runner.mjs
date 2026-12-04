// Trusted pre-pickup cancellation runner. Not a merchant endpoint.
// Only the existing approved synthetic dispatch and persisted intent choose
// credentials and order identity. A fresh provider GET precedes the write.
import {openCredentials} from './integration-credential-crypto.mjs';
import {lalamoveAccountFingerprint,lalamoveSignedRequest} from './integration-lalamove-merchant.mjs';
import {createUberMerchantTokenManager,uberPostgresTokenCache,uberClientFingerprint} from './integration-uber-merchant-token.mjs';
import {cancelPartnerSandbox,sandboxCancelLedger} from './integration-delivery-cancel.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
export function createSandboxCancelRunner({rpc,keyId,masterKey,fetcher=fetch,now=Date.now}){
 if(typeof rpc!=='function'||typeof keyId!=='string'||!keyId||!(masterKey instanceof Uint8Array)||masterKey.length!==32||typeof fetcher!=='function')throw Error('invalid_runner');
 const resolveKey=async k=>{if(k!==keyId)throw Error('unknown_key');return masterKey};
 return async function run(intentId){
  if(!uuid(intentId))throw Error('invalid_intent');
  const c=await rpc('pitacco_delivery_hub_sandbox_cancel_context',{p_intent:intentId}),a=c?.account;
  if(c?.intentId!==intentId||c.environment!=='sandbox'||!['lalamove','uber-direct'].includes(c.provider)||!uuid(c.dispatchId)||!uuid(c.orderId)||!uuid(c.storeId)||!uuid(a?.receiver_id)||a.store_id!==c.storeId||a.environment!=='sandbox'||a.revision!==c.credentialRevision||!Number.isSafeInteger(c.credentialRevision)||c.credentialRevision<1||c.possibleFeeAcknowledged!==true||c.storeCustodyConfirmed!==true)throw Error('intent_unavailable');
  const scope={provider:c.provider,storeId:c.storeId,environment:'sandbox',revision:c.credentialRevision};
  async function load(){
   const current=await rpc(c.provider==='lalamove'?'pitacco_lalamove_merchant_receiver_context':'pitacco_uber_merchant_receiver_context',{p_receiver:a.receiver_id,p_environment:'sandbox'});
   if(current?.receiver_id!==a.receiver_id||current.store_id!==scope.storeId||current.environment!=='sandbox'||current.revision!==scope.revision||current.account_fingerprint!==a.account_fingerprint||current.customer_id!==a.customer_id||current.client_fingerprint!==a.client_fingerprint)throw Error('credential_changed');
   return openCredentials(current.envelope,scope,resolveKey);
  }
  const common={intentId,dispatchId:c.dispatchId,orderId:c.orderId,storeId:c.storeId,provider:c.provider,providerOrderId:c.providerOrderId,environment:'sandbox',environmentVerified:true,syntheticFixtureVerified:true,bindingVerified:true,authorized:true,custody:'store',custodyVerified:true,possibleFeeAcknowledged:true,credentialRevision:c.credentialRevision,accountReference:c.accountReference};
  const send=async context=>cancelPartnerSandbox(context,{...sandboxCancelLedger(rpc,context),fetcher,now});
  if(c.provider==='lalamove'){
   if(!/^\d{1,19}$/.test(c.providerOrderId)||a.account_fingerprint!==c.accountReference)throw Error('account_mismatch');
   const fields=await load();
   try{
    if(await lalamoveAccountFingerprint(fields.api_key,'sandbox')!==c.accountReference)throw Error('account_mismatch');
    const r=await lalamoveSignedRequest(fields,'sandbox','GET','/v3/orders/'+c.providerOrderId,null,{fetcher,now});
    if(!r.ok)throw Error('preflight_unavailable');
    const d=(await r.json())?.data;
    if(d?.orderId!==c.providerOrderId)throw Error('binding_mismatch');
    const status=d.status==='ASSIGNING_DRIVER'?'searching':d.status==='ON_GOING'?'assigned':null;
    if(!status)throw Error('prepickup_not_confirmed');
    return await send({...common,status,fields});
   }finally{for(const k of Object.keys(fields))fields[k]=''}
  }
  if(!uuid(a.customer_id)||a.customer_id!==c.accountReference||!/^del_[A-Za-z0-9_-]{1,156}$/.test(c.providerOrderId))throw Error('account_mismatch');
  const manager=createUberMerchantTokenManager({loadCurrent:async()=>{
   const fields=await load();
   if(fields.customer_id!==a.customer_id||await uberClientFingerprint(fields.client_id)!==a.client_fingerprint)throw Error('account_mismatch');
   return {...scope,authorized:true,fields};
  },cache:uberPostgresTokenCache(rpc),keyId,masterKey,fetcher,now});
  const token=await manager.get();
  const r=await fetcher('https://api.uber.com/v1/customers/'+a.customer_id+'/deliveries/'+c.providerOrderId,{method:'GET',headers:{authorization:'Bearer '+token.accessToken,accept:'application/json'},redirect:'error',signal:AbortSignal.timeout(8000)});
  if(!r.ok){if([401,403].includes(r.status))await manager.invalidate(token).catch(()=>false);throw Error('preflight_unavailable')}
  const d=await r.json();
  if(d?.id!==c.providerOrderId||d.live_mode!==false)throw Error('binding_mismatch');
  const status=d.status==='pending'?'searching':d.status==='pickup'?'assigned':null;
  if(!status)throw Error('prepickup_not_confirmed');
  return send({...common,status,providerLiveMode:false,accessToken:token.accessToken,tokenScope:{...scope,accountReference:c.accountReference}});
 };
}
