import {build99EntregaTestDispatch} from './integration-99entrega-dispatch.mjs';
import {validContacts} from './integration-partner-sandbox-quote-preview.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const safe=(v,max)=>typeof v==='string'&&v.trim().length>0&&v.length<=max&&!/[\u0000-\u001f\u007f]/.test(v);
const future=(v,now)=>Number.isFinite(Date.parse(v))&&Date.parse(v)>now;
const stop=s=>s&&safe(s.address,400)&&Number.isFinite(s.lat)&&Math.abs(s.lat)<=90&&Number.isFinite(s.lng)&&Math.abs(s.lng)<=180;
const address=a=>a&&safe(a.street,300)&&safe(a.city,120)&&safe(a.state,2)&&/^\d{5}-?\d{3}$/.test(a.cep||'');
// Read-only preparation selects exactly the independently approved fixture.
export async function prepareApprovedDeliveryScenario({scope:s,provider,storeId,storeFixtures=[],partnerFixtures=[],rpc,flags={},now=Date.now()}){
 const result=(state,reason,vehicles=[],expiresAt=null)=>({state,reason,vehicles,expires_at:expiresAt,provider_called:false,dispatch_sent:false});
 if(!s||s.authorized!==true||s.environment!=='sandbox'||s.storeId!==storeId||!uuid(storeId)||!Number.isSafeInteger(s.credentialRevision)||s.credentialRevision<1)return result('blocked','account_unverified');
 if(provider==='99entrega'){
  if(!uuid(s.accountId))return result('blocked','account_unverified');
  const f=storeFixtures.filter(x=>x?.storeId===storeId&&x.accountId===s.accountId&&x.credentialRevision===s.credentialRevision&&future(x.approvedUntil,now));
  if(f.length!==1)return result('blocked','fixture_unavailable');
  try{const q=f[0].fixture;if(Object.keys(q).sort().join(',')!=='dropoff,pickup,postalKey,weight')throw Error();build99EntregaTestDispatch({environment:'sandbox',environmentVerified:true,testFixture:true,externalOrderId:'pitacco-test-preflight',estimateId:'validation-only',vehicle:'moto',...q});}catch{return result('blocked','fixture_invalid')}
  if(!flags.storeQuote99)return result('blocked','executor_disabled');
  return result('prepared','quote_ready',['moto'],f[0].approvedUntil);
 }
 if(!['lalamove','uber-direct'].includes(provider)||s.provider!==provider||!uuid(s.receiverId))return result('blocked','account_unverified');
 const matches=partnerFixtures.filter(f=>f?.provider===provider&&f.storeId===storeId&&f.credentialRevision===s.credentialRevision&&f.accountReference===s.accountReference&&future(f.approvedUntil,now));
 if(matches.length!==1)return result('blocked','fixture_unavailable');
 const f=matches[0];
 if(!flags.partnerQuote)return result('blocked','executor_disabled');
 if(provider==='uber-direct'){
  if(!uuid(s.accountReference)||!address(f.pickup)||!address(f.dropoff))return result('blocked','fixture_invalid');
  return result('prepared','comparison_only',[],f.approvedUntil);
 }
 if(!stop(f.pickup)||!stop(f.dropoff)||typeof f.cityCode!=='string'||!/^BR[ _][A-Z0-9]{2,8}$/.test(f.cityCode))return result('blocked','fixture_invalid');
 const mappings=Array.isArray(s.serviceMappings)?s.serviceMappings.filter(x=>x?.cityCode===f.cityCode&&x.environment==='sandbox'&&x.credentialRevision===s.credentialRevision&&x.accountFingerprint===s.accountReference&&x.serviceVerified===true&&['moto','bike'].includes(x.vehicle)):[];
 const modes=[...new Set(mappings.filter(x=>!mappings.some(y=>y.serviceType===x.serviceType&&y.vehicle!==x.vehicle)).map(x=>x.vehicle))];
 if(!modes.length)return result('blocked','service_unverified');
 if(!flags.lalamoveEnroll)return result('blocked','executor_disabled');
 if(!uuid(f.orderId)||! /^[0-9a-f]{64}$/.test(f.orderFingerprint||'')||!validContacts(f.dispatchFixture)||Date.parse(f.approvedUntil)>now+86400000)return result('blocked','synthetic_order_required');
 try{if(await rpc('pitacco_lalamove_sandbox_prepare',{p_store:storeId,p_order:f.orderId,p_order_fingerprint:f.orderFingerprint})!==true)return result('blocked','synthetic_order_changed')}catch{return result('blocked','synthetic_order_changed')}
 return result('prepared','quote_ready',modes,f.approvedUntil);
}
