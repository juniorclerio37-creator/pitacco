// Adapter wrappers. Lalamove merchant quotes and isolated 99Entrega/iFood
// sandbox fixtures. Provider-assigned vehicles must not be relabeled.
import {createDeliveryAdapterFactory} from './integration-delivery-hub.mjs';
import {quoteMerchantLalamoveModes} from './integration-lalamove-merchant-quotes.mjs';
import {quoteIfoodShippingTest} from './integration-ifood-shipping-quote.mjs';
import {quoteMerchantUberTest} from './integration-uber-merchant-quote.mjs';
import {quote99Entrega} from './integration-99entrega-quote.mjs';
export function createPitaccoDeliveryAdapters({loadLalamove,load99Entrega,loadIfoodShipping,loadUberDirect,fetcher=fetch,now=Date.now}={}){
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
 if(typeof loadIfoodShipping==='function')adapters['ifood-shipping']={async getQuotes(c,x){
  if(c.environment!=='sandbox'||c.distanceSource!=='partner'||c.routeMeters!==null)return {quotes:[]};
  const ctx=await loadIfoodShipping(c,x);
  if(!ctx||ctx.storeId!==c.storeId||ctx.orderId!==c.orderId||ctx.environment!==c.environment||ctx.merchantId!==x.accountReference||ctx.credentialRevision!==x.credentialRevision||ctx.connectionRevision!==x.connectionRevision||ctx.releaseRevision!==x.releaseRevision||ctx.routeRevision!==c.routeRevision||ctx.orderFingerprint!==c.orderFingerprint||ctx.basisFingerprint!==c.basisFingerprint||ctx.dropoff?.lat!==c.dropoff?.lat||ctx.dropoff?.lng!==c.dropoff?.lng)throw Error('credential_context_changed');
  const result=await quoteIfoodShippingTest(ctx,{fetcher,now});
  return {quotes:result.informational.map(q=>({...q,accountReference:x.accountReference,credentialRevision:x.credentialRevision,connectionRevision:x.connectionRevision,routeRevision:c.routeRevision,externalOrderId:c.externalOrderId,durationMinutes:q.durationMaxMinutes}))};
 }};
 if(typeof loadUberDirect==='function')adapters['uber-direct']={async getQuotes(c,x){
  if(c.environment!=='sandbox'||c.distanceSource!=='partner'||c.routeMeters!==null)return {quotes:[]};
  const ctx=await loadUberDirect(c,x);
  if(!ctx||ctx.storeId!==c.storeId||ctx.orderId!==c.orderId||ctx.environment!==c.environment||ctx.customerId!==x.accountReference||ctx.credentialRevision!==x.credentialRevision||ctx.connectionRevision!==x.connectionRevision||ctx.releaseRevision!==x.releaseRevision||ctx.routeRevision!==c.routeRevision||ctx.orderFingerprint!==c.orderFingerprint||ctx.basisFingerprint!==c.basisFingerprint||ctx.externalOrderId!==c.externalOrderId||JSON.stringify(ctx.pickup)!==JSON.stringify(c.pickup)||JSON.stringify(ctx.dropoff)!==JSON.stringify(c.dropoff))throw Error('credential_context_changed');
  const q=await quoteMerchantUberTest(ctx,{tokenManager:ctx.tokenManager,fetcher,now});
  return {quotes:[],informational:[q]};
 }};
 return createDeliveryAdapterFactory(adapters);
}
