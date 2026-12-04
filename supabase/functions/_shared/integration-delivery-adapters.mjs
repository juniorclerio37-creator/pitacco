// Adapter wrappers. Only Lalamove merchant quote and 99Entrega verified sandbox
// are registered here. Uber/iFood must not invent guaranteed modal selection.
import {createDeliveryAdapterFactory} from './integration-delivery-hub.mjs';
import {quoteMerchantLalamoveModes} from './integration-lalamove-merchant-quotes.mjs';
import {quote99Entrega} from './integration-99entrega-quote.mjs';
export function createPitaccoDeliveryAdapters({loadLalamove,load99Entrega,fetcher=fetch,now=Date.now}={}){
 const adapters={};
 if(typeof loadLalamove==='function')adapters.lalamove={async getQuotes(c,x){
  const ctx=await loadLalamove(c,x);
  if(!ctx||ctx.storeId!==c.storeId||ctx.orderId!==c.orderId||ctx.environment!==c.environment||ctx.credentialRevision!==x.credentialRevision||ctx.accountFingerprint!==x.accountReference||ctx.routeRevision!==c.routeRevision||ctx.routeMeters!==c.routeMeters||ctx.distanceSource!==c.distanceSource||ctx.basisFingerprint!==c.basisFingerprint||ctx.externalOrderId!==c.externalOrderId)throw Error('credential_context_changed');
  const result=await quoteMerchantLalamoveModes(ctx,{fetcher,now});
  return {quotes:result.quotes.map(q=>({...q,accountReference:x.accountReference,connectionRevision:x.connectionRevision}))};
 }};
 if(typeof load99Entrega==='function')adapters['99entrega']={async getQuotes(c,x){
  if(c.environment!=='sandbox')return {quotes:[]};
  const ctx=await load99Entrega(c,x);
  if(!ctx||ctx.storeId!==c.storeId||ctx.orderId!==c.orderId||ctx.environment!==c.environment||ctx.credentialRevision!==x.credentialRevision||ctx.accountReference!==x.accountReference||ctx.routeRevision!==c.routeRevision||ctx.routeMeters!==c.routeMeters||ctx.distanceSource!==c.distanceSource||ctx.basisFingerprint!==c.basisFingerprint||ctx.externalOrderId!==c.externalOrderId||ctx.motoServiceVerified!==true)throw Error('credential_context_changed');
  const q=await quote99Entrega({...ctx,vehicle:'moto'},{fetcher,now});
  return {quotes:[{...q,storeId:c.storeId,orderId:c.orderId,routeRevision:c.routeRevision,accountReference:x.accountReference,credentialRevision:x.credentialRevision,connectionRevision:x.connectionRevision,vehicleVerified:true}]};
 }};
 return createDeliveryAdapterFactory(adapters);
}
