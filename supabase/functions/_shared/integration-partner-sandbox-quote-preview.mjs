// Synthetic quotation preview only. Never writes an order or a reservable quote.
// Reuse existing tenant credential loaders, signed requests and token cache.
import {openCredentials} from './integration-credential-crypto.mjs';
import {quoteMerchantLalamoveModes} from './integration-lalamove-merchant-quotes.mjs';
import {lalamoveAccountFingerprint} from './integration-lalamove-merchant.mjs';
import {createUberMerchantTokenManager,uberPostgresTokenCache,uberClientFingerprint} from './integration-uber-merchant-token.mjs';
import {quoteUberDirect} from './integration-partner-quotes.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
export function createPartnerSandboxQuotePreview({rpc,keyId,masterKey,loadFixture,fetcher=fetch,now=Date.now,newId=()=>crypto.randomUUID()}={}){
 if(typeof rpc!=='function'||typeof loadFixture!=='function'||!keyId||!(masterKey instanceof Uint8Array)||masterKey.length!==32)throw Error('invalid_runner');
 return async({scope:s,recheck})=>{
  if(!s?.authorized||!['lalamove','uber-direct'].includes(s.provider)||s.environment!=='sandbox'||![s.storeId,s.receiverId].every(uuid)||!Number.isSafeInteger(s.credentialRevision)||s.credentialRevision<1||typeof recheck!=='function')throw Error('invalid_scope');
  const f=await loadFixture(s);
  if(!f||f.provider!==s.provider||f.storeId!==s.storeId||f.credentialRevision!==s.credentialRevision||f.accountReference!==s.accountReference||!Number.isFinite(Date.parse(f.approvedUntil))||Date.parse(f.approvedUntil)<=now())throw Error('fixture_unavailable');
  const assertCurrent=async()=>{if(Date.parse(f.approvedUntil)<=now())throw Error('fixture_expired');await recheck()};
  const context={provider:s.provider,storeId:s.storeId,environment:'sandbox',revision:s.credentialRevision};
  const load=async()=>{
   await assertCurrent();
   const a=await rpc(s.provider==='lalamove'?'pitacco_lalamove_merchant_receiver_context':'pitacco_uber_merchant_receiver_context',{p_receiver:s.receiverId,p_environment:'sandbox'});
   if(a?.store_id!==s.storeId||a.receiver_id!==s.receiverId||a.environment!=='sandbox'||a.revision!==s.credentialRevision||(s.provider==='lalamove'?a.account_fingerprint:a.customer_id)!==s.accountReference)throw Error('credential_scope_mismatch');
   const fields=await openCredentials(a.envelope,context,async k=>{if(k!==keyId)throw Error('unknown_key');return masterKey});
   if(s.provider==='lalamove'?await lalamoveAccountFingerprint(fields.api_key,'sandbox')!==s.accountReference:fields.customer_id!==s.accountReference||await uberClientFingerprint(fields.client_id)!==a.client_fingerprint)throw Error('account_mismatch');
   return fields;
  };
  const syntheticId=newId();if(!uuid(syntheticId))throw Error('invalid_fixture');
  const externalOrderId='pitacco-test-'+syntheticId;
  let rows;
  if(s.provider==='lalamove'){
   if(!Array.isArray(s.serviceMappings)||typeof f.cityCode!=='string')throw Error('service_mapping_unavailable');
   const fields=await load();
   try{
    const q=await quoteMerchantLalamoveModes({storeId:s.storeId,orderId:syntheticId,environment:'sandbox',bindingVerified:true,quoteAuthorized:true,routeVerified:true,cityVerified:true,credentialRevision:s.credentialRevision,routeRevision:1,cityCode:f.cityCode,externalOrderId,distanceSource:'partner',routeMeters:null,serviceMappings:s.serviceMappings,accountFingerprint:s.accountReference,fields,pickup:f.pickup,dropoff:f.dropoff},{fetcher,now});
    rows=q.quotes;
   }finally{for(const k of Object.keys(fields))fields[k]=''}
  }else{
   if(!uuid(s.accountReference))throw Error('account_mismatch');
   const manager=createUberMerchantTokenManager({loadCurrent:async()=>({...context,authorized:true,fields:await load()}),cache:uberPostgresTokenCache(rpc),keyId,masterKey,fetcher,now});
   const token=await manager.get();
   if(token.scope.storeId!==s.storeId||token.scope.revision!==s.credentialRevision||token.scope.environment!=='sandbox')throw Error('token_scope_changed');
   await assertCurrent();
   rows=[await quoteUberDirect({environment:'sandbox',environmentVerified:true,testFixture:true,externalOrderId,customerId:s.accountReference,accessToken:token.accessToken,pickup:f.pickup,dropoff:f.dropoff},{fetcher,now})];
  }
  await assertCurrent();
  return rows.filter(q=>q.provider===s.provider&&q.environment==='sandbox'&&q.externalOrderId===externalOrderId&&Number.isSafeInteger(q.feeCents)&&q.feeCents>=0&&q.expiresAt>now()&&(s.provider==='uber-direct'?q.distanceMeters===null&&q.vehicle===null:['moto','bike'].includes(q.vehicle)&&Number.isSafeInteger(q.distanceMeters)&&q.distanceMeters>=1&&q.distanceMeters<=(q.vehicle==='bike'?3000:7000))).map(q=>({fee_cents:q.feeCents,vehicle:q.vehicle,distance_meters:q.distanceMeters,duration_minutes:q.durationMinutes,expires_at:new Date(q.expiresAt).toISOString(),contractible:false}));
 };
}
