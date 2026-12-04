// Reuse the existing 99Entrega quote, dispatch fingerprint and token manager.
import {openCredentials} from './integration-credential-crypto.mjs';
import {create99EntregaTokenManager} from './integration-99entrega-token-manager.mjs';
import {quote99Entrega} from './integration-99entrega-quote.mjs';
import {build99EntregaTestDispatch,dispatchFingerprint} from './integration-99entrega-dispatch.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
export function create99EntregaQuoteRunner({rpc,keyId,masterKey,loadFixture,fetcher=fetch,now=Date.now,newId=()=>crypto.randomUUID()}={}){
 if(typeof rpc!=='function'||typeof loadFixture!=='function'||!keyId||!(masterKey instanceof Uint8Array)||masterKey.length!==32)throw Error('invalid_runner');
 return async({accountId,credentialRevision,recheck})=>{
  if(!uuid(accountId)||!Number.isSafeInteger(credentialRevision)||credentialRevision<1||typeof recheck!=='function')throw Error('invalid_scope');
  const f=await loadFixture(accountId,credentialRevision);
  if(!f||Object.keys(f).sort().join(',')!=='dropoff,pickup,postalKey,weight')throw Error('fixture_unavailable');
  const testOrderId=newId(),externalOrderId='pitacco-test-'+testOrderId;
  if(!uuid(testOrderId))throw Error('invalid_fixture');
  const scope={provider:'99entrega',environment:'sandbox',storeId:null,revision:credentialRevision};
  const loadCurrent=async()=>{
   const c=await rpc('pitacco_99entrega_bound_sandbox_credential',{p_account:accountId,p_revision:credentialRevision});
   if(c?.accountId!==accountId||c.provider!==scope.provider||c.environment!==scope.environment||c.storeId!==null||c.revision!==credentialRevision||c.environmentVerified!==true)throw Error('credential_scope_mismatch');
   return {...scope,fields:await openCredentials(c.envelope,scope,async k=>{if(k!==keyId)throw Error('unknown_key');return masterKey})};
  };
  const dispatch={environment:'sandbox',environmentVerified:true,testFixture:true,externalOrderId,vehicle:'moto',pickup:f.pickup,dropoff:f.dropoff,postalKey:f.postalKey,weight:f.weight};
  // Validate the full synthetic payload before any provider call.
  build99EntregaTestDispatch({...dispatch,estimateId:'validation-only'});
  await recheck();
  const manager=create99EntregaTokenManager({loadCurrent,fetcher,now});
  const token=await manager.get();
  await recheck();
  const q=await quote99Entrega({...dispatch,pickup:f.pickup.address,dropoff:f.dropoff.address,accessToken:token.accessToken},{fetcher,now});
  if(q.vehicle!=='moto'||q.externalOrderId!==externalOrderId||!Number.isSafeInteger(q.distanceMeters)||q.distanceMeters<1||q.distanceMeters>7000)throw Error('unsupported_distance');
  const fingerprint=await dispatchFingerprint(build99EntregaTestDispatch({...dispatch,estimateId:q.estimateId}));
  await recheck();
  const saved=await rpc('pitacco_99entrega_test_quote_record',{p_account:accountId,p_revision:credentialRevision,p_test_order:testOrderId,p_external:externalOrderId,p_estimate:q.estimateId,p_fee:q.feeCents,p_quoted:new Date(q.createdAt).toISOString(),p_expires:new Date(q.expiresAt).toISOString(),p_fingerprint:fingerprint});
  if(!uuid(saved?.quoteId)||saved.feeCents!==q.feeCents||saved.credentialRevision!==credentialRevision||saved.environment!=='sandbox')throw Error('quote_persistence_unconfirmed');
  return saved;
 };
}
