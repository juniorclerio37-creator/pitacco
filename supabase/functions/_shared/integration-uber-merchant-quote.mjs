// Synthetic sandbox quotation only. No booking, no paid routing, no invented distance.
// https://developer.uber.com/docs/deliveries/get-started
import {quoteUberDirect} from './integration-partner-quotes.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const hash=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.test(v);
const rev=v=>Number.isSafeInteger(v)&&v>0;
export async function quoteMerchantUberTest(c,{tokenManager,fetcher,now=Date.now}={}){
 if(c?.environment!=='sandbox'||c.environmentVerified!==true||c.testFixture!==true||c.bindingVerified!==true||c.routeVerified!==true||c.quoteAuthorized!==true||c.marketplaceManaged!==false||c.distanceSource!=='partner'||c.routeMeters!==null||![c.storeId,c.orderId,c.customerId].every(uuid)||!hash(c.basisFingerprint)||!hash(c.orderFingerprint)||!hash(c.clientFingerprint)||![c.credentialRevision,c.routeRevision].every(rev)||typeof tokenManager?.get!=='function'||typeof fetcher!=='function')throw Error('unverified_context');
 const token=await tokenManager.get(),s=token?.scope;
 if(s?.provider!=='uber-direct'||s.environment!==c.environment||s.storeId!==c.storeId||s.revision!==c.credentialRevision||s.clientFingerprint!==c.clientFingerprint||!Number.isSafeInteger(token.expiresAt)||token.expiresAt<=now()+2000)throw Error('token_scope_changed');
 const q=await quoteUberDirect({...c,accessToken:token.accessToken},{fetcher,now});
 if(!/^dqt_[A-Za-z0-9_-]+$/.test(q.estimateId)||q.expiresAt-q.createdAt>900000)throw Error('invalid_response');
 return {...q,storeId:c.storeId,orderId:c.orderId,routeRevision:c.routeRevision,accountReference:c.customerId,credentialRevision:c.credentialRevision,connectionRevision:c.connectionRevision,distanceMeters:null,vehicle:null,contractible:false,reason:'distance_unconfirmed'};
}
