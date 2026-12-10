import {openCredentials} from './integration-credential-crypto.mjs';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
// Activation is explicit and pinned. Saving or rotating the staged credential
// cannot silently switch the identity used by an existing homologation run.
export function createIfoodShippingVaultReader({env,rpc}){
 const clientId=env('IFOOD_SHIPPING_TEST_VAULT_CLIENT_ID')||'';
 const revision=Number(env('IFOOD_SHIPPING_TEST_VAULT_REVISION')||0);
 const enabled=Boolean(clientId||revision);
 if(!enabled)return null;
 return async()=>{
  const production=env('IFOOD_PRODUCTION_CLIENT_ID'),distributed=env('IFOOD_DISTRIBUTED_CLIENT_ID');
  if(!uuid.test(clientId)||!Number.isSafeInteger(revision)||revision<1||!uuid.test(production||'')||(Boolean(distributed)!==Boolean(env('IFOOD_DISTRIBUTED_CLIENT_SECRET')))||(distributed&&!uuid.test(distributed))||!env('IFOOD_PRODUCTION_CLIENT_SECRET')||[production,distributed].filter(Boolean).some(x=>x.toLowerCase()===clientId.toLowerCase()))throw Error('shipping-vault-activation-invalid');
  const keyId=env('PITACCO_INTEGRATION_MASTER_KEY_ID'),encoded=env('PITACCO_INTEGRATION_MASTER_KEY');
  if(!/^[A-Za-z0-9+/]{43}=$/.test(encoded||''))throw Error('shipping-vault-key-unavailable');
  const key=Uint8Array.from(atob(encoded),c=>c.charCodeAt(0));
  try{
   if(key.length!==32||btoa(String.fromCharCode(...key))!==encoded)throw Error('shipping-vault-key-unavailable');
   const envelope=await rpc('pitacco_ifood_shipping_vault_runtime',{p_revision:revision});
   if(envelope?.revision!==revision||envelope.key_id!==keyId)throw Error('shipping-vault-revision-unavailable');
   const fields=await openCredentials(envelope,{provider:'ifood-shipping',environment:'sandbox',storeId:null,revision},async()=>key);
   if(fields.client_id!==clientId||typeof fields.client_secret!=='string'||!fields.client_secret||fields.client_secret.length>2048||/\s/.test(fields.client_secret))throw Error('shipping-vault-identity-mismatch');
   return {clientId,clientSecret:fields.client_secret,revision};
  }finally{key.fill(0);}
 };
}
