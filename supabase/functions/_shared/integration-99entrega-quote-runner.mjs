// Reuse the existing 99Entrega quote, dispatch fingerprint and token manager.
import {create99EntregaCancelRunner,create99EntregaCancelReconciler} from './integration-99entrega-cancel-runner.mjs';
import {openCredentials} from './integration-credential-crypto.mjs';
import {create99EntregaTokenManager} from './integration-99entrega-token-manager.mjs';
import {quote99Entrega} from './integration-99entrega-quote.mjs';
import {build99EntregaTestDispatch,dispatchFingerprint,dispatch99EntregaTest} from './integration-99entrega-dispatch.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
function boundManager({rpc,keyId,masterKey,accountId,credentialRevision,fetcher,now,storeId=null}){
  const scope={provider:'99entrega',environment:'sandbox',storeId,revision:credentialRevision};
  const loadCurrent=async()=>{
   const c=await rpc(storeId===null?'pitacco_99entrega_bound_sandbox_credential':'pitacco_99entrega_store_bound_sandbox_credential',{p_account:accountId,p_revision:credentialRevision,...(storeId===null?{}:{p_store:storeId})});
   if(c?.accountId!==accountId||c.provider!==scope.provider||c.environment!==scope.environment||c.storeId!==storeId||c.revision!==credentialRevision||c.environmentVerified!==true)throw Error('credential_scope_mismatch');
   return {...scope,fields:await openCredentials(c.envelope,scope,async k=>{if(k!==keyId)throw Error('unknown_key');return masterKey})};
  };
 return create99EntregaTokenManager({loadCurrent,fetcher,now,storeId});
}
export function create99EntregaQuoteRunner({rpc,keyId,masterKey,loadFixture,fetcher=fetch,now=Date.now,newId=()=>crypto.randomUUID()}={}){
 if(typeof rpc!=='function'||typeof loadFixture!=='function'||!keyId||!(masterKey instanceof Uint8Array)||masterKey.length!==32)throw Error('invalid_runner');
 return async({accountId,credentialRevision,recheck,storeId=null,actorId=null,sessionId=null})=>{
  if(!uuid(accountId)||!Number.isSafeInteger(credentialRevision)||credentialRevision<1||typeof recheck!=='function')throw Error('invalid_scope');
  if(storeId!==null&&(!uuid(storeId)||!uuid(actorId)||!uuid(sessionId)))throw Error('invalid_store_scope');
  const f=await loadFixture(accountId,credentialRevision,storeId);
  if(!f||Object.keys(f).sort().join(',')!=='dropoff,pickup,postalKey,weight')throw Error('fixture_unavailable');
  const testOrderId=newId(),externalOrderId='pitacco-test-'+testOrderId;
  if(!uuid(testOrderId))throw Error('invalid_fixture');
  const manager=boundManager({rpc,keyId,masterKey,accountId,credentialRevision,fetcher,now,storeId});
  const dispatch={environment:'sandbox',environmentVerified:true,testFixture:true,externalOrderId,vehicle:'moto',pickup:f.pickup,dropoff:f.dropoff,postalKey:f.postalKey,weight:f.weight};
  // Validate the full synthetic payload before any provider call.
  build99EntregaTestDispatch({...dispatch,estimateId:'validation-only'});
  await recheck();
  const token=await manager.get();
  await recheck();
  const q=await quote99Entrega({...dispatch,pickup:f.pickup.address,dropoff:f.dropoff.address,accessToken:token.accessToken},{fetcher,now});
  if(q.vehicle!=='moto'||q.externalOrderId!==externalOrderId||!Number.isSafeInteger(q.distanceMeters)||q.distanceMeters<1||q.distanceMeters>7000)throw Error('unsupported_distance');
  const fingerprint=await dispatchFingerprint(build99EntregaTestDispatch({...dispatch,estimateId:q.estimateId}));
  await recheck();
  const saved=await rpc(storeId===null?'pitacco_99entrega_test_quote_record':'pitacco_99entrega_store_quote_record',{...(storeId===null?{}:{p_store:storeId,p_actor:actorId,p_session:sessionId}),p_account:accountId,p_revision:credentialRevision,p_test_order:testOrderId,p_external:externalOrderId,p_estimate:q.estimateId,p_fee:q.feeCents,p_quoted:new Date(q.createdAt).toISOString(),p_expires:new Date(q.expiresAt).toISOString(),p_fingerprint:fingerprint});
  if(!uuid(saved?.quoteId)||saved.feeCents!==q.feeCents||saved.credentialRevision!==credentialRevision||saved.environment!=='sandbox'||(storeId!==null&&saved.storeId!==storeId))throw Error('quote_persistence_unconfirmed');
  return saved;
 };
}

export function create99EntregaPortalDispatchRunner({rpc,keyId,masterKey,loadFixture,fetcher=fetch,now=Date.now}={}){
 if(typeof rpc!=='function'||typeof loadFixture!=='function'||!keyId||!(masterKey instanceof Uint8Array)||masterKey.length!==32)throw Error('invalid_runner');
 return async({scenarioId,reservationId,accountId,credentialRevision,feeCents,recheck,storeId=null})=>{
  if(![scenarioId,reservationId,accountId].every(uuid)||!Number.isSafeInteger(credentialRevision)||credentialRevision<1||!Number.isSafeInteger(feeCents)||feeCents<0||typeof recheck!=='function')throw Error('invalid_scope');
  if(storeId!==null&&!uuid(storeId))throw Error('invalid_store_scope');
  const scope=storeId===null?{}:{p_store:storeId};
  const c=await rpc(storeId===null?'pitacco_99entrega_portal_dispatch_context':'pitacco_99entrega_store_portal_dispatch_context',{...scope,p_reservation:reservationId});
  if((c?.storeId??null)!==storeId||c?.scenario_id!==scenarioId||c.reservation_id!==reservationId||c.accountId!==accountId||c.credentialRevision!==credentialRevision||c.fee_cents!==feeCents||c.environment!=='sandbox'||!/^pitacco-test-[0-9a-f-]{36}$/.test(c.externalOrderId||'')||!/^[0-9a-f]{64}$/.test(c.fingerprint||''))throw Error('reservation_unavailable');
  const f=await loadFixture(accountId,credentialRevision,storeId);
  if(!f||Object.keys(f).sort().join(',')!=='dropoff,pickup,postalKey,weight')throw Error('fixture_unavailable');
  const context={environment:'sandbox',environmentVerified:true,testFixture:true,externalOrderId:c.externalOrderId,estimateId:c.estimateId,vehicle:'moto',pickup:f.pickup,dropoff:f.dropoff,postalKey:f.postalKey,weight:f.weight,accountId,confirmedFeeCents:feeCents};
  if(await dispatchFingerprint(build99EntregaTestDispatch(context))!==c.fingerprint)throw Error('fixture_changed');
  await recheck();
  const manager=boundManager({rpc,keyId,masterKey,accountId,credentialRevision,fetcher,now,storeId});
  const token=await manager.get();
  return dispatch99EntregaTest({...context,accessToken:token.accessToken},{reservationId,fetcher,
   begin:async id=>{await recheck();const claim=await rpc(storeId===null?'pitacco_99entrega_dispatch_begin':'pitacco_99entrega_store_dispatch_begin',{...scope,p_reservation:id});if(claim?.credentialRevision!==credentialRevision||(claim?.storeId??null)!==storeId)throw Error('credential_changed');return claim},
   finish:(id,reference)=>rpc('pitacco_99entrega_dispatch_finish',{p_reservation:id,p_provider_reference:reference})
  });
 };
}

export function create99EntregaPortalCancelRunner({rpc,keyId,masterKey,fetcher=fetch,now=Date.now}={}){
 return async({intentId,accountId,credentialRevision,reconcile,recheck,storeId=null})=>{
  if(!uuid(intentId)||!uuid(accountId)||!Number.isSafeInteger(credentialRevision)||credentialRevision<1||typeof reconcile!=='boolean'||typeof recheck!=='function')throw Error('invalid_scope');
  if(storeId!==null&&!uuid(storeId))throw Error('invalid_store_scope');
  const getToken=async c=>{
   if((c.storeId??null)!==storeId||c.accountId!==accountId||c.credentialRevision!==credentialRevision||c.intentId!==intentId)throw Error('credential_scope_mismatch');
   await recheck();
   const token=await boundManager({rpc,keyId,masterKey,accountId,credentialRevision,fetcher,now,storeId}).get();
   return {...token,accountId,credentialRevision,environment:'sandbox',environmentVerified:true};
  };
  const guardedRpc=async(name,body)=>{
   if(['pitacco_99entrega_test_cancel_begin','pitacco_99entrega_test_cancel_reconcile_finish'].includes(name))await recheck();
   if(storeId!==null&&['pitacco_99entrega_test_cancel_context','pitacco_99entrega_test_cancel_begin','pitacco_99entrega_test_cancel_reconcile_context','pitacco_99entrega_test_cancel_reconcile_finish'].includes(name))return rpc(name.replace('_test_cancel_','_store_cancel_'),{...body,p_store:storeId});
   return rpc(name,body);
  };
  const make=reconcile?create99EntregaCancelReconciler:create99EntregaCancelRunner;
  return make({rpc:guardedRpc,getToken,fetcher})(intentId);
 };
}
