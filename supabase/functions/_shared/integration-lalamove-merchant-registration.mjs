import {openCredentials} from './integration-credential-crypto.mjs';
import {lalamoveAccountFingerprint,lalamoveSignedRequest} from './integration-lalamove-merchant.mjs';
import {lalamoveMerchantWebhookPath} from './integration-lalamove-webhook.mjs';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
// Only a server-authorized sandbox claim may reach this function.
// Do not retry PATCH after a timeout: the remote URL might have changed.
export async function registerMerchantLalamoveSandbox(c,{resolveKey,finish,fetcher=fetch,now=Date.now}={}){
 if(c?.environment!=='sandbox'||!uuid.test(c.store_id||'')||!uuid.test(c.claim||'')||!uuid.test(c.receiver_id||'')||!Number.isSafeInteger(c.revision)||c.revision<1||!Number.isSafeInteger(c.handshake_until)||c.handshake_until<=now()||c.handshake_until>now()+90000||typeof finish!=='function')throw Error('unverified_context');
 const url='https://pitacco.com.br'+lalamoveMerchantWebhookPath('sandbox',c.receiver_id);
 let registered=false,fields;
 try{
  fields=await openCredentials(c.envelope,{provider:'lalamove',storeId:c.store_id,environment:'sandbox',revision:c.revision},resolveKey);
  if(await lalamoveAccountFingerprint(fields.api_key,'sandbox')!==c.account_fingerprint)throw Error('account_mismatch');
  const r=await lalamoveSignedRequest(fields,'sandbox','PATCH','/v3/webhook',{data:{url}},{fetcher,now});
  if(r.status===200){const d=await r.json();registered=d?.data?.url===url}
 }catch{/* result stays uncertain; do not repeat mutation */}
 finally{if(fields){fields.api_key='';fields.api_secret=''}}
 const result=await finish({p_store:c.store_id,p_claim:c.claim,p_registered:registered});
 if(result?.registration_state!==(registered?'registered':'uncertain')||result?.dispatch_enabled!==false)throw Error('registration_unconfirmed');
 return {registration_state:result.registration_state,events_verified:result.events_verified===true,dispatch_enabled:false};
}
