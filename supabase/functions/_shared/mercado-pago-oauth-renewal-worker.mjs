// Server-only bounded renewal worker. No HTTP listener and no scheduler here.
// The scheduler must inject the trusted service RPC and server key resolver.
import {openCredentials,sealCredentials} from './integration-credential-crypto.mjs';
import {refreshMercadoPagoProductionToken} from './mercado-pago-production-oauth.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const revision=v=>Number.isSafeInteger(v)&&v>0&&v<Number.MAX_SAFE_INTEGER;
const merchantId=v=>typeof v==='string'&&/^[1-9][0-9]{0,29}$/.test(v);
const context=(storeId,revision)=>({provider:'mercado-pago',environment:'production',storeId,revision});
export async function runMercadoPagoRenewals({enabled=false,rpc,keyId,masterKey,fetcher=fetch,now=Date.now,limit=3}={}){
 const counts={selected:0,completed:0,skipped:0,review:0,unconfirmed:0};
 if(enabled!==true)return counts;
 if(typeof rpc!=='function'||typeof keyId!=='string'||!keyId||!(masterKey instanceof Uint8Array)||masterKey.length!==32||!Number.isInteger(limit)||limit<1||limit>5)throw Error('renewal_worker_configuration_invalid');
 const candidates=await rpc('pitacco_mp_oauth_renewal_due',{p_limit:limit});
 if(!Array.isArray(candidates)||candidates.length>limit)throw Error('renewal_candidates_invalid');
 counts.selected=candidates.length;
 const unpack=(e,storeId,r)=>{
  if(e?.key_id!==keyId||e.revision!==r)throw Error('renewal_envelope_mismatch');
  return openCredentials(e,context(storeId,r),async()=>masterKey);
 };
 for(const candidate of candidates){
  const store=candidate?.store_id,r=candidate?.credential_revision;
  if(!uuid(store)||!revision(r)){counts.skipped++;continue}
  const args={p_store:store,p_revision:r};
  let claim;
  try{
   claim=await rpc('pitacco_mp_oauth_renewal_claim',args);
   if(!claim){counts.skipped++;continue}
   if(!uuid(claim.claim_id)||claim.store_id!==store||claim.credential_revision!==r||!revision(claim.platform_revision))throw Error('renewal_claim_invalid');
  }catch{counts.unconfirmed++;continue}
  const ids={...args,p_claim:claim.claim_id};
  try{
   const scope=await rpc('pitacco_mp_oauth_renewal_scope',ids);
   if(!scope||scope.claim_id!==claim.claim_id||scope.store_id!==store||!merchantId(scope.merchant_user_id)||scope.expires_at!==claim.expires_at)throw Error('renewal_scope_invalid');
   const platform=await unpack(scope.platform,null,claim.platform_revision),old=await unpack(scope.merchant,store,r);
   const oldExpiry=Date.parse(scope.expires_at),clock=now();
   if(old.merchant_user_id!==scope.merchant_user_id||old.live_mode!=='true'||Date.parse(old.expires_at)!==oldExpiry||!Number.isFinite(oldExpiry)||oldExpiry<=clock)throw Error('renewal_scope_mismatch');
   // Exactly one provider exchange per durable claim. No automatic retry.
   const fields=await refreshMercadoPagoProductionToken({client_id:platform.client_id,client_secret:platform.client_secret,refresh_token:old.refresh_token,merchant_user_id:scope.merchant_user_id},{fetcher,now:clock});
   if(Date.parse(fields.expires_at)<=oldExpiry)throw Error('renewal_expiry_invalid');
   const e=await sealCredentials(fields,context(store,r+1),keyId,masterKey);
   const payload={...ids,p_merchant:scope.merchant_user_id,p_expires_at:fields.expires_at,p_key_id:e.key_id,p_iv:e.iv,p_ciphertext:e.ciphertext};
   // A lost database response may replay the identical already sealed commit;
   // this never repeats the provider request or creates a second revision.
   let saved;
   try{saved=await rpc('pitacco_mp_oauth_renewal_commit',payload)}catch{saved=await rpc('pitacco_mp_oauth_renewal_commit',payload)}
   if(saved?.completed!==true||saved.revision!==r+1)throw Error('renewal_commit_unconfirmed');
   counts.completed++;
  }catch{
   try{if(await rpc('pitacco_mp_oauth_renewal_review',ids)===true)counts.review++;else counts.unconfirmed++}catch{counts.unconfirmed++}
  }
 }
 return counts;
}
